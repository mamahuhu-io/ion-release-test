import { defineCollection } from "astro:content";
import { glob } from "astro/loaders";
import { z } from "astro/zod";

const pages = defineCollection({
  loader: glob({ pattern: "**/*.md", base: "./src/content" }),
  schema: z.object({
    title: z.string(),
    description: z.string(),
    locale: z.enum(["zh", "en"]),
    route: z.string(),
    section: z.enum(["docs", "privacy", "releases", "open-source"]),
    order: z.number().default(0),
  }),
});

export const collections = { pages };
