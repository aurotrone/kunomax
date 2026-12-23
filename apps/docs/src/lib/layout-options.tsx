import type { BaseLayoutProps } from 'fumadocs-ui/layouts/shared';
import { navigationLabel } from './navigation-data';
import { localizedHref, MARKETPLACE_URL, publicHref, type Locale } from './urls';

export function layoutOptions(locale: Locale): BaseLayoutProps {
  return {
    nav: {
      url: localizedHref('/', locale),
      title: <><img src={publicHref('/img/logo.png')} alt="" width={28} height={28} className="dark:hidden" /><img src={publicHref('/img/logo-dark.png')} alt="" width={28} height={28} className="hidden dark:block" /><span>Kunomax Agent</span></>,
    },
    githubUrl: 'https://github.com/aurotrone/kunomax',
    links: [
      { text: navigationLabel('Docs', locale), url: localizedHref('/', locale) },
      { text: navigationLabel('Skills', locale), url: MARKETPLACE_URL.skills, external: true },
      { text: navigationLabel('Plugins', locale), url: MARKETPLACE_URL.plugins, external: true },
      { text: navigationLabel('Download', locale), url: 'https://kunomaxagent.com/', external: true },
      { text: navigationLabel('Discord', locale), url: 'https://github.com/aurotrone/kunomax', external: true },
    ],
    themeSwitch: { enabled: true },
  };
}
