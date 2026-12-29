local scriptDir = arg[0]:match('(.*/)') or './'
local ROOT = scriptDir .. '..'
dofile(scriptDir .. 'support/fivem_stubs.lua')

local focusCalls, messages, callbacks = {}, {}, {}
SetNuiFocus = function(focus, cursor)
    focusCalls[#focusCalls + 1] = { focus = focus, cursor = cursor }
end
SendNUIMessage = function(message) messages[#messages + 1] = message end
RegisterNUICallback = function(name, callback) callbacks[name] = callback end
Citizen.CreateThread = function() end
WebViewRelayMethods = {}
Obelisk = { onServer = function() end }
exports = function() end

local WebView = dofile(ROOT .. '/core/client/Services/WebView.lua')

WebView.focus()
assert(WebView.state.focus and WebView.state.cursor, 'focus should acquire NUI focus and cursor')

local messagesBeforeBlur = #messages
WebView.blur()
assert(not WebView.state.focus and not WebView.state.cursor, 'blur should release focus and cursor')
assert(#messages == messagesBeforeBlur, 'blur should not hide or message the webview')

WebView.focus()
WebView.hide()
assert(not WebView.state.focus and not WebView.state.cursor, 'hide should release focus and cursor')
assert(messages[#messages].eventname == 'core:client:webview-hide', 'hide should send the hide message')
assert(focusCalls[#focusCalls].focus == false and focusCalls[#focusCalls].cursor == false,
    'hide should reuse blur to release NUI focus')

print('WebView focus and blur: 3/3 passed')
