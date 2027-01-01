/** Minimal ambient declarations for bundled pure-JS markdown packages. */
declare module 'mdast-util-from-markdown' {
  export function fromMarkdown(markdown: string, options?: {
    extensions?: unknown[]
    mdastExtensions?: unknown[]
  }): unknown
}

declare module 'mdast-util-gfm' {
  export function gfmFromMarkdown(...args: unknown[]): unknown
  export function gfmToMarkdown(...args: unknown[]): unknown
}

declare module 'micromark-extension-gfm' {
  export function gfm(options?: unknown): unknown
  export function gfmHtml(options?: unknown): unknown
}

declare module 'mdast-util-to-string' {
  export function toString(node: unknown, options?: unknown): string
}
