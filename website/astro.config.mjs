import { defineConfig } from "astro/config";
import { unified } from "@astrojs/markdown-remark";
import removeDocumentTitle from "./scripts/remove-document-title.mjs";

export default defineConfig({
  site: "https://ion.mamahuhu.io",
  output: "static",
  // Keep the v6 whitespace behavior; v7 defaults to JSX whitespace.
  compressHTML: true,
  devToolbar: { enabled: false },
  trailingSlash: "never",
  markdown: {
    // Keep the two remark plugins on the unified pipeline.
    processor: unified({
      remarkPlugins: [removeDocumentTitle],
    }),
    shikiConfig: { themes: { light: "github-light", dark: "github-dark" } },
  },
});
