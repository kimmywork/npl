# NPL documentation source

Start at the [documentation home](index.md). [Guides](guide/index.md) teach users how to build with NPL; [References](reference/index.md) describe compatibility and how to maintain NPL itself.

## Preview a documentation change

From this directory, with the same Node major version as the Pages workflow:

```sh
npm ci
npm run docs:dev
npm run docs:build
```

Run the build before opening a PR. It checks internal page links and generates the static site. Navigation is defined in `.vitepress/config.mts`. Keep existing page routes when rewriting their contents, and add new pages to the appropriate sidebar and section index.
