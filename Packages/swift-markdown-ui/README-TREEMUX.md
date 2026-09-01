# MarkdownUI Runtime Package for Treemux

This directory vendors the MarkdownUI runtime used by Treemux.

- Upstream: https://github.com/gonzalezreal/swift-markdown-ui
- Version: 2.4.1
- Commit: `5f613358148239d0292c0cef674a3c2314737f9e`
- License: MIT (see `LICENSE`)

The runtime source is copied from the resolved upstream checkout, excluding
documentation, examples, snapshots, and build artifacts. The local package
keeps the upstream module and product names (`MarkdownUI`) so Treemux can use
it without changing imports.

Intentional Treemux modifications are limited to:

1. Retaining source ranges during Markdown parsing/rendering so rendered
   content can synchronize semantic scroll positions.
2. Emitting block geometry preferences used by Treemux's semantic scroll
   synchronization.

The local test target intentionally depends only on `MarkdownUI`; the unused
upstream SnapshotTesting package dependency is not included.
