import { Suspense, lazy } from 'react'

import { loadMonacoEditor } from '@/services/monaco'

type MonacoEditorProps = Omit<
  import('@monaco-editor/react').EditorProps,
  'beforeMount'
>

let monacoEditorBundle: Awaited<ReturnType<typeof loadMonacoEditor>>

const MonacoEditorView = (props: MonacoEditorProps) => {
  const { Editor, beforeEditorMount } = monacoEditorBundle

  return <Editor {...props} beforeMount={beforeEditorMount} />
}

const MonacoEditorContent = lazy(async () => {
  monacoEditorBundle = await loadMonacoEditor()
  return { default: MonacoEditorView }
})

export const MonacoEditor = (props: MonacoEditorProps) => (
  <Suspense fallback={null}>
    <MonacoEditorContent {...props} />
  </Suspense>
)
