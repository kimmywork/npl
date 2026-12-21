import { defineConfig } from 'vitepress'

import llmstxt, { copyOrDownloadAsMarkdownButtons } from 'vitepress-plugin-llms'

// https://vitepress.dev/reference/site-config
export default defineConfig({
  title: "NPL Programming Language",
  description: "Another Scheme Implementation/Dialect.",
  ignoreDeadLinks: true,
  markdown: {
    config: (md) => {
      md.use(copyOrDownloadAsMarkdownButtons);
    },
  },
  vite: {
    plugins: [
      llmstxt(),
    ],
  },
  themeConfig: {
    // https://vitepress.dev/reference/default-theme-config
    nav: [
      { text: 'Home', link: '/' },
      { text: 'Guides', link: '/guide' },
      { text: 'Reference', link: '/reference/srfis' }
    ],

    sidebar: {
      "/guide/": [
        {
          text: 'Guides',
          base: "/guide",
          items: [
            { text: 'Getting Started', link: '/getting-started' },
            { text: 'NPL Primer', link: '/npl-primer' }
          ]
        },
        {
          text: 'Library & utility',
          base: "/guide",
          items: [
            { text: "Package & Native Packages", link: "/native-packages"},
            { text: "Threads and Concurrency", link: "/thread"},
            { text: "Atomic Operations", link: "/atomic"},
            { text: "Control Operators", link: "/control"},
            { text: "Async I/O, Networking, Filesystem, and Web/Data Libraries", link: "/net-and-web"},
            { text: "Platform & Standard Library Extensions", link: "/platform-and-stdlib-extensions"},
            { text: "Time", link: "/time"},
            { text: "POSIX Library", link: "/posix"},
            { text: "C Functions From NPL", link: "/ffi"},
          ]
        },
        {
          text: 'Toolchain',
          base: "/guide/toolchain",
          items: [
            { text: "Compiler Toolchain, `npl`, and `nplup`", link: "/toolchain"},
            { text: "Rainbow tool", link: "/rainbow"},
            { text: "Linter", link: "/lint"},
          ]
        },
      ],
      "/": [
        {
          text: "References",
          base: "/reference",
          items: [
            { text: "Implemented SRFIs", link: "/srfis"}
          ]
        },
        {
          text: "Advanced Topics",
          base: "/reference",
          collapsed: true,
          items: [
            { text: "In-process diagnostics", link: "/diagnostics"},
            { text: "Procedure representations and the application paths", link: "/procedure-representations"},
            { text: "R7RS-small Conformance", link: "/r7rs-conformance"},
            { text: "Extending NPL", link: "/extending"},
            { text: "Verification", link: "/testing"},
            { text: "Frozen Bootstrap Artifacts", link: "/bootstrap"},
          ]
        },
      ]
    },

    socialLinks: [
      { icon: 'github', link: 'https://github.com/npl-lang' },
      { icon: 'twitter', link: 'https://x.com/kenpusney' }
    ]
  }
})
