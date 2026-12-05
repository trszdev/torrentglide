/**
 * What the installers say, in the 12 languages of TorrentGlide's pages
 * (range-player/src/core/i18n.ts). build.ts writes them into the .pkg's
 * welcome and conclusion pages (one .lproj per language, which Installer
 * picks by the system's language) and into the .exe's messages.json, which
 * picks by Windows' display language. `{log}` is the setup log's path.
 */

export interface InstallerText {
  /** The .pkg's first page. */
  welcome: string
  /** The .pkg's last page and the .exe's message: rqbit runs, the page turns green. */
  done: string
  /** The .exe's message when install.ps1 failed; the reason follows. */
  failed: string
  /** After `failed`: where the whole output is. */
  log: string
  /** The .exe's message after -Uninstall. */
  uninstalled: string
}

export const INSTALLER_TEXT = {
  en: {
    welcome:
      'This installs TorrentGlide’s torrent service (rqbit) for your user. It doesn’t need an administrator password.',
    done: 'The torrent service is installed and running. Go back to TorrentGlide in your browser.',
    failed: 'The setup didn’t finish:',
    log: 'Details are in {log}.',
    uninstalled: 'The torrent service is removed.',
  },
  ru: {
    welcome:
      'Будет установлен торрент-сервис TorrentGlide (rqbit) для вашего пользователя. Пароль администратора не нужен.',
    done: 'Торрент-сервис установлен и работает. Вернитесь в TorrentGlide в браузере.',
    failed: 'Установка не завершилась:',
    log: 'Подробности — в {log}.',
    uninstalled: 'Торрент-сервис удалён.',
  },
  uk: {
    welcome:
      'Буде встановлено торент-сервіс TorrentGlide (rqbit) для вашого користувача. Пароль адміністратора не потрібен.',
    done: 'Торент-сервіс встановлено, і він працює. Поверніться до TorrentGlide у браузері.',
    failed: 'Встановлення не завершилося:',
    log: 'Подробиці — у {log}.',
    uninstalled: 'Торент-сервіс видалено.',
  },
  de: {
    welcome:
      'Hiermit wird der Torrent-Dienst von TorrentGlide (rqbit) für deinen Benutzer installiert. Ein Administratorpasswort ist nicht nötig.',
    done: 'Der Torrent-Dienst ist installiert und läuft. Kehre im Browser zu TorrentGlide zurück.',
    failed: 'Die Einrichtung wurde nicht abgeschlossen:',
    log: 'Details stehen in {log}.',
    uninstalled: 'Der Torrent-Dienst wurde entfernt.',
  },
  fr: {
    welcome:
      'Ceci installe le service torrent de TorrentGlide (rqbit) pour votre utilisateur. Aucun mot de passe administrateur n’est nécessaire.',
    done: 'Le service torrent est installé et en marche. Revenez à TorrentGlide dans votre navigateur.',
    failed: 'L’installation n’a pas abouti :',
    log: 'Les détails sont dans {log}.',
    uninstalled: 'Le service torrent est supprimé.',
  },
  es: {
    welcome:
      'Esto instala el servicio de torrents de TorrentGlide (rqbit) para tu usuario. No hace falta contraseña de administrador.',
    done: 'El servicio de torrents está instalado y en marcha. Vuelve a TorrentGlide en tu navegador.',
    failed: 'La instalación no terminó:',
    log: 'Los detalles están en {log}.',
    uninstalled: 'El servicio de torrents se ha eliminado.',
  },
  it: {
    welcome:
      'Viene installato il servizio torrent di TorrentGlide (rqbit) per il tuo utente. Non serve la password di amministratore.',
    done: 'Il servizio torrent è installato e in funzione. Torna a TorrentGlide nel browser.',
    failed: 'L’installazione non è terminata:',
    log: 'I dettagli sono in {log}.',
    uninstalled: 'Il servizio torrent è stato rimosso.',
  },
  'pt-BR': {
    welcome:
      'Isto instala o serviço de torrents do TorrentGlide (rqbit) para o seu usuário. Não é preciso senha de administrador.',
    done: 'O serviço de torrents está instalado e funcionando. Volte ao TorrentGlide no navegador.',
    failed: 'A instalação não terminou:',
    log: 'Os detalhes estão em {log}.',
    uninstalled: 'O serviço de torrents foi removido.',
  },
  pl: {
    welcome:
      'Zostanie zainstalowana usługa torrentów TorrentGlide (rqbit) dla Twojego użytkownika. Hasło administratora nie jest potrzebne.',
    done: 'Usługa torrentów jest zainstalowana i działa. Wróć do TorrentGlide w przeglądarce.',
    failed: 'Instalacja nie została ukończona:',
    log: 'Szczegóły są w {log}.',
    uninstalled: 'Usługa torrentów została usunięta.',
  },
  tr: {
    welcome:
      'Bu, TorrentGlide’ın torrent hizmetini (rqbit) kullanıcınız için kurar. Yönetici parolası gerekmez.',
    done: 'Torrent hizmeti kuruldu ve çalışıyor. Tarayıcınızda TorrentGlide’a dönün.',
    failed: 'Kurulum tamamlanamadı:',
    log: 'Ayrıntılar {log} dosyasında.',
    uninstalled: 'Torrent hizmeti kaldırıldı.',
  },
  ja: {
    welcome:
      'TorrentGlide のトレントサービス（rqbit）をこのユーザーにインストールします。管理者パスワードは不要です。',
    done: 'トレントサービスをインストールし、起動しました。ブラウザの TorrentGlide に戻ってください。',
    failed: 'セットアップを完了できませんでした:',
    log: '詳細は {log} にあります。',
    uninstalled: 'トレントサービスを削除しました。',
  },
  'zh-CN': {
    welcome:
      '将为当前用户安装 TorrentGlide 的种子服务（rqbit）。不需要管理员密码。',
    done: '种子服务已安装并正在运行。请回到浏览器中的 TorrentGlide。',
    failed: '安装未完成：',
    log: '详细信息见 {log}。',
    uninstalled: '种子服务已移除。',
  },
} satisfies Record<string, InstallerText>

export type InstallerLanguage = keyof typeof INSTALLER_TEXT

/** Installer's .lproj folder for a language: macOS names them with an underscore. */
export const lproj = (language: InstallerLanguage) => `${language.replace('-', '_')}.lproj`
