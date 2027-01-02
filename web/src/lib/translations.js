import { reactive } from 'vue'
import Obelisk from '../obelisk.js'

const GET_TRANSLATIONS_EVENT = 'core:client:getTranslations'
const TRANSLATIONS_CHANGED_EVENT = 'core:client:translationsChanged'

export const translationState = reactive({
  locale: null,
  messages: {},
})

let translationsRevision = 0
let requestRevision = 0
let subscribed = false

function applyTranslations(payload) {
  if (
    !payload ||
    typeof payload.locale !== 'string' ||
    !payload.messages ||
    typeof payload.messages !== 'object' ||
    Array.isArray(payload.messages)
  ) {
    return false
  }

  translationState.locale = payload.locale
  translationState.messages = { ...payload.messages }
  return true
}

export function setTranslations(payload) {
  if (!applyTranslations(payload)) return false
  translationsRevision++
  return true
}

export function _(key, params = {}) {
  const translationKey = String(key ?? '')
  const message = translationState.messages[translationKey]
  const template = typeof message === 'string' ? message : translationKey
  const values = params && typeof params === 'object' ? params : {}

  return template.replace(/\{([a-zA-Z0-9_.-]+)\}/g, (placeholder, name) => {
    if (!Object.prototype.hasOwnProperty.call(values, name)) return placeholder
    return String(values[name])
  })
}

export const Translations = {
  _: _,
  get locale() {
    return translationState.locale
  },
  get messages() {
    return translationState.messages
  },
}

function onTranslationsChanged(payload) {
  setTranslations(payload)
}

export async function requestTranslations() {
  const requestId = ++requestRevision
  const currentTranslationsRevision = translationsRevision

  try {
    const payload = await Obelisk.emit(GET_TRANSLATIONS_EVENT, {})
    if (requestId === requestRevision && currentTranslationsRevision === translationsRevision) {
      setTranslations(payload)
    }
  } catch (error) {
    console.warn('[Obelisk] Unable to load translations', error)
  }
}

export function installTranslations(app) {
  app.config.globalProperties._ = _
  app.config.globalProperties.Translations = Translations
  app.mixin({
    // Vue reserves `_` for component internals; expose it as component data so
    // precompiled templates can still resolve the requested global helper.
    data: () => ({ _: _ }),
  })

  if (!subscribed) {
    Obelisk.on(TRANSLATIONS_CHANGED_EVENT, onTranslationsChanged)
    subscribed = true
  }

  return requestTranslations()
}
