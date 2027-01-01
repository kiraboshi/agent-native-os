/**
 * Typed facade over `../shared/text.js` (plain ESM JavaScript shared with Host).
 * Bundled statically by esbuild into the client bundle.
 */
// @ts-ignore -- plain JS module without sibling .d.ts
import {
  anchorOfText as _anchorOfText,
  extractHeadings as _extractHeadings,
  classifyHref as _classifyHref,
  extractQueryTerms as _extractQueryTerms,
  isMemoryBaseName as _isMemoryBaseName,
} from '../shared/text.js'

export function anchorOfText(text: string): string {
  return _anchorOfText(text)
}

export interface ExtractedHeading {
  level: number
  text: string
  anchor: string
  line: number
}

export function extractHeadings(markdown: string): ExtractedHeading[] {
  return _extractHeadings(markdown) as ExtractedHeading[]
}

export interface ClassifiedHref {
  kind: 'anchor' | 'external' | 'ref' | 'page'
  href: string
  anchor?: string
  url?: string
  ref?: string
  path?: string
}

export function classifyHref(basePath: string, href: string): ClassifiedHref {
  return _classifyHref(basePath, href) as ClassifiedHref
}

export function extractQueryTerms(query: string): string[] {
  return _extractQueryTerms(query) as string[]
}

export function isMemoryBaseName(name: string): boolean {
  return Boolean(_isMemoryBaseName(name))
}
