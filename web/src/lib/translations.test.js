import * as Vue from 'vue'
import { createRenderer, nextTick } from 'vue'
import { compile } from '@vue/compiler-dom'

const listeners = new Map()
globalThis.window = globalThis
globalThis.location = { href: 'https://cfx-nui-core/core/html/index.html' }
globalThis.addEventListener = (name, callback) => {
  listeners.set(name, callback)
}

const { _, Translations, installTranslations, setTranslations } = await import('./translations.js')

const tests = []
function test(name, fn) { tests.push({ name, fn }) }

function eq(actual, expected, message) {
  if (actual !== expected) {
    throw new Error(`${message || 'assertion failed'}\n     expected: ${expected}\n     actual:   ${actual}`)
  }
}

function pushTranslations(payload) {
  listeners.get('message')({
    data: {
      eventname: 'core:client:translationsChanged',
      args: [payload],
    },
  })
}

const renderer = createRenderer({
  createElement: (type) => ({ type, children: [], props: {}, text: '' }),
  createText: (text) => ({ type: '#text', text }),
  createComment: (text) => ({ type: '#comment', text }),
  setText: (node, text) => { node.text = text },
  setElementText: (node, text) => { node.text = text; node.children = [] },
  parentNode: (node) => node.parent || null,
  nextSibling: (node) => {
    if (!node.parent) return null
    return node.parent.children[node.parent.children.indexOf(node) + 1] || null
  },
  insert: (node, parent, anchor = null) => {
    if (node.parent) {
      const oldIndex = node.parent.children.indexOf(node)
      if (oldIndex !== -1) node.parent.children.splice(oldIndex, 1)
    }
    node.parent = parent
    const index = anchor ? parent.children.indexOf(anchor) : -1
    if (index === -1) parent.children.push(node)
    else parent.children.splice(index, 0, node)
  },
  remove: (node) => {
    if (!node.parent) return
    const index = node.parent.children.indexOf(node)
    if (index !== -1) node.parent.children.splice(index, 1)
    node.parent = null
  },
  patchProp: (node, key, _previous, value) => { node.props[key] = value },
})

function compileModuleTemplate(template) {
  const code = compile(template, { mode: 'module' }).code
  const imports = code.match(/^import \{ (.+) \} from "vue"\n/)
  const helpers = imports[1].split(', ').map((binding) => {
    const [name, alias] = binding.split(' as ')
    return [alias || name, Vue[name]]
  })
  const body = code
    .replace(imports[0], '')
    .replace('export function render', 'function render')
  return new Function(...helpers.map(([name]) => name), `${body}\nreturn render`)(
    ...helpers.map(([, helper]) => helper),
  )
}

test('translation keys fall back to themselves and interpolate named values', () => {
  eq(_('missing.key'), 'missing.key', 'missing key fallback')

  setTranslations({
    locale: 'en',
    messages: {
      greeting: 'Hello {name}',
      status: '{count} items, ready: {ready}',
      supported: '{first_name} {user.name} {role-id} { first_name }',
    },
  })

  eq(_('greeting', { name: 'Nia' }), 'Hello Nia', 'translated value')
  eq(_('status', { count: 0, ready: false }), '0 items, ready: false', 'falsy parameter values')
  eq(
    _('supported', { first_name: 'Nia', 'user.name': 'Ada', 'role-id': 'Admin', ' first_name ': 'Wrong' }),
    'Nia Ada Admin { first_name }',
    'only Lua-compatible placeholders interpolate',
  )
  eq(_('missing {name}', { name: 'Nia' }), 'missing Nia', 'fallback interpolation')
  eq(_('greeting'), 'Hello {name}', 'unprovided placeholder remains visible')
  eq(Translations.locale, 'en', 'current locale')
})

test('Vue globals render and update from pushed translations in standalone preview', async () => {
  const app = renderer.createApp({
    render: compileModuleTemplate('<span>{{ _(\'greeting\', { name: \'Nia\' }) }} | {{ Translations._(\'greeting\', { name: \'Sam\' }) }}</span>'),
  })
  const originalLog = console.log
  console.log = () => {}
  try {
    await installTranslations(app)
  } finally {
    console.log = originalLog
  }

  eq(app.config.globalProperties._, _, 'Vue global translator')
  eq(app.config.globalProperties.Translations._, _, 'Vue Translations namespace')

  const container = { type: 'root', children: [], props: {} }
  app.mount(container)
  eq(container.children[0].text, 'Hello Nia | Hello Sam', 'compiled Vue template resolves both globals')

  pushTranslations({
    locale: 'fr',
    messages: { greeting: 'Bonjour {name}' },
  })
  await nextTick()

  eq(Translations.locale, 'fr', 'pushed locale')
  eq(_('greeting', { name: 'Nia' }), 'Bonjour Nia', 'pushed value')
  eq(_('status'), 'status', 'pushed map replaces the previous map')
  eq(container.children[0].text, 'Bonjour Nia | Bonjour Sam', 'compiled template updates reactively')
  app.unmount()
})

test('a pushed update wins over an older initial getTranslations response', async () => {
  let resolveFetch
  const originalFetch = globalThis.fetch
  window.invokeNative = () => {}
  globalThis.fetch = () => new Promise((resolve) => { resolveFetch = resolve })

  try {
    const app = renderer.createApp({ render: () => null })
    const initialRequest = installTranslations(app)

    pushTranslations({
      locale: 'th',
      messages: { greeting: 'สวัสดี {name}' },
    })

    resolveFetch({
      ok: true,
      json: async () => ({ locale: 'en', messages: { greeting: 'Hello {name}' } }),
    })
    await initialRequest

    eq(Translations.locale, 'th', 'late initial response did not roll back locale')
    eq(_('greeting', { name: 'Nia' }), 'สวัสดี Nia', 'late initial response did not roll back messages')
  } finally {
    globalThis.fetch = originalFetch
    delete window.invokeNative
  }
})

let passed = 0
const failures = []

for (const current of tests) {
  try {
    await current.fn()
    passed++
    console.log('  ok   - ' + current.name)
  } catch (error) {
    failures.push(current.name)
    console.log('  FAIL - ' + current.name)
    console.log('         ' + String(error.message || error).replaceAll('\n', '\n         '))
  }
}

console.log(`\n${passed} passed, ${failures.length} failed`)
process.exit(failures.length === 0 ? 0 : 1)
