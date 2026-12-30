import { createApp } from 'vue'
import './style.css'
import App from './App.vue'
import router from './router'
import { installTranslations } from './lib/translations.js'

const app = createApp(App)
app.use(router)
installTranslations(app)
app.mount('#app')
