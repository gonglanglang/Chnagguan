import { readFileSync } from "node:fs";
import { getPluginsList } from "./build/plugins";
import { include, exclude } from "./build/optimize";
import { type UserConfigExport, type ConfigEnv, type Plugin, loadEnv } from "vite";
import {
  root,
  alias,
  wrapperEnv,
  pathResolve,
  __APP_INFO__
} from "./build/utils";

/**
 * 生产构建时直接复制并外部引用已预压缩的零依赖 ES 模块（JSXGraph / MathLive），
 * 避免 Rollup 重复解析近 2MB 的预压缩单文件造成低配构建机（2C/1.7G）堆内存飙升与 OOM；
 * 统一以 `.js` 扩展名自托管在 `/static/js/` 下，确保各类 Nginx 默认 MIME 类型均返回 `application/javascript`，
 * 且不依赖任何外部 CDN。
 */
function prebuiltVendorEsmPlugin(publicBase: string): Plugin {
  const normalizedBase = publicBase.endsWith("/") ? publicBase : `${publicBase}/`;
  const entries = [
    {
      specifier: "jsxgraph",
      assetRelPath: "static/js/jsxgraphcore-1.14.3.js",
      sourceFile: pathResolve(
        "./node_modules/jsxgraph/distrib/jsxgraphcore.mjs",
        import.meta.url
      )
    },
    {
      specifier: "mathlive",
      assetRelPath: "static/js/mathlive-0.111.4.js",
      sourceFile: pathResolve(
        "./node_modules/mathlive/mathlive.min.mjs",
        import.meta.url
      )
    }
  ];
  const bySpecifier = new Map(entries.map(e => [e.specifier, e]));
  return {
    name: "guoguanla-prebuilt-vendor-esm",
    apply: "build",
    enforce: "pre",
    resolveId(source) {
      const hit = bySpecifier.get(source);
      if (hit) {
        return { id: `${normalizedBase}${hit.assetRelPath}`, external: true };
      }
      return null;
    },
    generateBundle() {
      for (const entry of entries) {
        const code = readFileSync(entry.sourceFile, "utf-8").replace(
          /\n?\/\/# sourceMappingURL=.*$/m,
          ""
        );
        this.emitFile({
          type: "asset",
          fileName: entry.assetRelPath,
          source: code
        });
      }
    }
  };
}

export default ({ command, mode }: ConfigEnv): UserConfigExport => {
  const { VITE_CDN, VITE_PORT, VITE_COMPRESSION, VITE_PUBLIC_PATH } =
    wrapperEnv(loadEnv(mode, root));
  const isBuild = command === "build";
  return {
    base: VITE_PUBLIC_PATH,
    root,
    resolve: {
      alias: [
        // 开发模式指向 JSXGraph 预打包单文件产物；生产模式由 jsxgraphPrebuiltPlugin 直接复制并外部引用
        ...(!isBuild
          ? [
              {
                find: /^jsxgraph$/,
                replacement: pathResolve(
                  "./node_modules/jsxgraph/distrib/jsxgraphcore.mjs",
                  import.meta.url
                )
              }
            ]
          : []),
        ...Object.entries(alias).map(([find, replacement]) => ({
          find,
          replacement
        }))
      ]
    },
    // 服务端渲染
    server: {
      // 端口号
      port: VITE_PORT,
      host: "0.0.0.0",
      // 本地跨域代理 -> 转发至 Java 后端 8080
      proxy: {
        "/api": {
          target: "http://localhost:8080",
          changeOrigin: true
        }
      },
      // 预热文件以提前转换和缓存结果，降低启动期间的初始页面加载时长并防止转换瀑布
      warmup: {
        clientFiles: ["./index.html", "./src/{views,components}/*"]
      }
    },
    plugins: [
      prebuiltVendorEsmPlugin(VITE_PUBLIC_PATH || "/"),
      ...getPluginsList(VITE_CDN, VITE_COMPRESSION, command)
    ],
    // https://cn.vitejs.dev/config/dep-optimization-options.html#dep-optimization-options
    optimizeDeps: {
      include,
      exclude
    },
    // 使用 Vite 原生 esbuild 剥离 console.log（Go 实现零 V8 堆内存开销，替代高内存的 vite-plugin-remove-console）
    esbuild: isBuild ? { pure: ["console.log"] } : undefined,
    build: {
      // https://cn.vitejs.dev/guide/build.html#browser-compatibility
      target: "es2015",
      sourcemap: false,
      reportCompressedSize: false,
      // 消除打包大小超过500kb警告
      chunkSizeWarningLimit: 4000,
      rollupOptions: {
        maxParallelFileOps: 4,
        input: {
          index: pathResolve("./index.html", import.meta.url)
        },
        // 静态资源分类打包与重型三方库拆包，降低低配构建机峰值内存并提升浏览器缓存命中率
        output: {
          chunkFileNames: "static/js/[name]-[hash].js",
          entryFileNames: "static/js/[name]-[hash].js",
          assetFileNames: "static/[ext]/[name]-[hash].[ext]",
          manualChunks(id) {
            if (!id.includes("node_modules")) return;
            if (id.includes("echarts") || id.includes("zrender"))
              return "vendor-echarts";
            if (id.includes("@wangeditor")) return "vendor-wangeditor";
            if (id.includes("mathlive") || id.includes("katex"))
              return "vendor-math";
            if (id.includes("element-plus")) return "vendor-element-plus";
          }
        }
      }
    },
    define: {
      __INTLIFY_PROD_DEVTOOLS__: false,
      __APP_INFO__: JSON.stringify(__APP_INFO__)
    }
  };
};
