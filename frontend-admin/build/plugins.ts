import { cdn } from "./cdn";
import vue from "@vitejs/plugin-vue";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { viteBuildInfo } from "./info";
import svgLoader from "vite-svg-loader";
import Icons from "unplugin-icons/vite";
import type { ConfigEnv, PluginOption } from "vite";
import vueJsx from "@vitejs/plugin-vue-jsx";
import tailwindcss from "@tailwindcss/vite";
import { configCompressPlugin } from "./compress";
import removeNoMatch from "vite-plugin-router-warn";
import { visualizer } from "rollup-plugin-visualizer";
import { codeInspectorPlugin } from "code-inspector-plugin";

const iconCollectionCache: Record<string, any> = {};
function loadIconCollection(name: string) {
  if (!iconCollectionCache[name]) {
    const file = resolve(process.cwd(), `node_modules/@iconify/json/json/${name}.json`);
    iconCollectionCache[name] = JSON.parse(readFileSync(file, "utf-8"));
  }
  return iconCollectionCache[name];
}

export function getPluginsList(
  VITE_CDN: boolean,
  VITE_COMPRESSION: ViteCompression,
  command: ConfigEnv["command"] = "serve"
): PluginOption[] {
  const lifecycle = process.env.npm_lifecycle_event;
  const isBuild = command === "build";
  return [
    tailwindcss(),
    vue({
      template: {
        compilerOptions: {
          isCustomElement: tag => tag.startsWith("math-")
        }
      }
    }),
    // jsx、tsx语法支持
    vueJsx(),
    // 仅开发模式启用 IDE 跳转与路由提示插件，避免生产构建占用额外内存
    !isBuild
      ? codeInspectorPlugin({
          bundler: "vite",
          hideConsole: true
        })
      : null,
    viteBuildInfo(),
    !isBuild ? removeNoMatch() : null,
    // svg组件化支持
    svgLoader(),
    // 自动按需加载图标（直接读取本地 @iconify/json，避免向上级目录回溯扫描）
    Icons({
      compiler: "vue3",
      scale: 1,
      customCollections: {
        ep: () => loadIconCollection("ep"),
        ri: () => loadIconCollection("ri")
      }
    }),
    VITE_CDN ? cdn : null,
    configCompressPlugin(VITE_COMPRESSION),
    // 打包分析
    lifecycle === "report"
      ? visualizer({ open: true, brotliSize: true, filename: "report.html" })
      : (null as any)
  ];
}
