import { defineConfig } from 'vitepress'

import llmstxt, { copyOrDownloadAsMarkdownButtons } from 'vitepress-plugin-llms'

// https://vitepress.dev/reference/site-config
export default defineConfig({
  title: "NPL Programming Language",
  description: "Tutorials and implementation references for NPL, an R7RS-small Scheme.",
  // This temporary review note links to repository files and local CI artifacts.
  ignoreDeadLinks: [(_link, source) => /(?:^|[/\\])coverage-ci-review\.md$/.test(source)],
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
      { text: 'Guides', link: '/guide/' },
      { text: 'References', link: '/reference/' },
      { text: 'API', link: '/api/index.html', target: '_self' }
    ],

    sidebar: {
      "/guide/": [
        {
          text: 'Start here',
          items: [
            { text: 'Guide index', link: '/guide/' },
            { text: 'Getting Started', link: '/guide/getting-started' },
            { text: 'NPL Primer', link: '/guide/npl-primer' }
          ]
        },
        {
          text: 'Language fundamentals',
          items: [
            { text: 'Libraries and imports', link: '/guide/libraries' },
            { text: 'Records, values, and errors', link: '/guide/program-structure' },
            { text: 'Dynamic scope and control', link: '/guide/control' },
            { text: 'Macros', link: '/guide/macros' }
          ]
        },
        {
          text: 'Common libraries',
          items: [
            { text: 'Files, ports, and paths', link: '/guide/io' },
            { text: 'Networking and async I/O', link: '/guide/net-and-web' },
            { text: 'Concurrency', link: '/guide/thread' },
            { text: 'Atomics', link: '/guide/atomic' },
            { text: 'Web and data', link: '/guide/web' },
            { text: 'Choosing data libraries', link: '/guide/platform-and-stdlib-extensions' },
            { text: 'Time', link: '/guide/time' },
            { text: 'POSIX', link: '/guide/posix' }
          ]
        },
        {
          text: 'Toolchain and extensions',
          items: [
            { text: 'npl, nplc, npli, and nplup', link: '/guide/toolchain/toolchain' },
            { text: 'Lint', link: '/guide/toolchain/lint' },
            { text: 'Rainbow', link: '/guide/toolchain/rainbow' },
            { text: 'Generate API documentation', link: '/guide/toolchain/doc' },
            { text: 'Tests and coverage', link: '/guide/toolchain/testing' },
            { text: 'Profiling', link: '/guide/toolchain/profiling' },
            { text: 'Packages and native packages', link: '/guide/native-packages' },
            { text: 'C FFI', link: '/guide/ffi' }
          ]
        }
      ],
      "/reference/": [
        {
          text: 'Standards and compatibility',
          items: [
            { text: 'Reference index', link: '/reference/' },
            { text: 'Implemented SRFIs', link: '/reference/srfis' },
            { text: 'Reader syntax and extensions', link: '/reference/reader' },
            { text: 'Debug Adapter Protocol', link: '/reference/debug-adapter' },
            { text: 'R7RS-small compatibility', link: '/reference/r7rs-conformance' }
          ]
        },
        {
          text: 'Developing NPL',
          items: [
            { text: 'Extending NPL', link: '/reference/extending' },
            { text: 'Testing and CI', link: '/reference/testing' },
            { text: 'Debugging and diagnostics', link: '/reference/diagnostics' },
            { text: 'Performance and profiling', link: '/reference/performance' }
          ]
        },
        {
          text: 'Project core knowledge',
          items: [
            { text: 'Architecture and runtime models', link: '/reference/architecture' },
            { text: 'Shared reader and frontend', link: '/reference/frontend-convergence' },
            { text: 'Procedure representations', link: '/reference/procedure-representations' },
            { text: 'Native ABI and ownership', link: '/reference/native-abi' },
            { text: 'Bootstrap and seed maintenance', link: '/reference/bootstrap' }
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
