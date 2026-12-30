import { setLang, useLang, type Lang } from '../lang';
import './lang-switch.css';

const LANGS: { lang: Lang; name: string }[] = [{ lang: 'fr', name: 'Français' }, { lang: 'en', name: 'English' }];

/** The language of the screens: FR and EN side by side, the one in use inked. Each is named in its own language. */
export function LangSwitch() {
  const now = useLang();
  return (
    <div className="langs" role="group" aria-label="Langue, Language">
      {LANGS.map(({ lang, name }) => (
        <button key={lang} type="button" lang={lang} title={name} aria-label={name} aria-pressed={lang === now} onClick={() => { setLang(lang); }}>{lang.toUpperCase()}</button>
      ))}
    </div>
  );
}
