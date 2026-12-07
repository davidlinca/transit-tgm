import { getLocales } from 'expo-localization';
import i18n from 'i18next';
import { initReactI18next } from 'react-i18next';
import en from './locales/en.json';
import hu from './locales/hu.json';
import ro from './locales/ro.json';

/** Limbi suportate. Pentru o limbă nouă: adaugă fișierul în locales/ și o intrare aici. */
export const LANGUAGES = {
  ro: { label: 'Română', resources: ro },
  hu: { label: 'Magyar', resources: hu },
  en: { label: 'English', resources: en },
} as const;

export type Language = keyof typeof LANGUAGES;

function deviceLanguage(): Language {
  const code = getLocales()[0]?.languageCode;
  return code && code in LANGUAGES ? (code as Language) : 'ro';
}

void i18n.use(initReactI18next).init({
  resources: Object.fromEntries(Object.entries(LANGUAGES).map(([k, v]) => [k, { translation: v.resources }])),
  lng: deviceLanguage(),
  fallbackLng: 'ro',
  interpolation: { escapeValue: false },
});

export default i18n;
