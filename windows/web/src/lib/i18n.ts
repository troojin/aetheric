import type { IconName } from "@/components/ui/Icon";

export type Locale = "en" | "es" | "fr" | "pt" | "de";

export const LOCALES: { code: Locale; label: string }[] = [
  { code: "en", label: "EN" },
  { code: "es", label: "ES" },
  { code: "fr", label: "FR" },
  { code: "pt", label: "PT" },
  { code: "de", label: "DE" },
];

export interface Translation {
  discordCta: string;
  back: string;
  heroTitle: string;
  heroSubtitle: string;
  heroPrimaryCta: string;
  heroSecondaryCta: string;
  capabilities: { icon: IconName; title: string; body: string }[];
  cloudTitle: string;
  cloudBody: string;
  featuresTitle: string;
  featuresSubtitle: string;
  features: { icon: IconName; title: string; body: string }[];
  platformsTitle: string;
  platformsSubtitle: string;
  landingPlatforms: { name: string; logo: string; note: string; available: boolean }[];
  faqTitle: string;
  faqs: { q: string; a: string }[];
  bottomTitle: string;
  bottomSubtitle: string;
  bottomCta: string;
  downloadTitle: string;
  downloadSubtitle: string;
  downloadPlatforms: {
    id: "android" | "ios" | "windows";
    name: string;
    logo: string;
    note: string;
    available: boolean;
    cta: string;
  }[];
  iosModalTitle: string;
  androidModalTitle: string;
  directInstallTitle: string;
  directInstallSubtitle: string;
  downloadIpaTitle: string;
  downloadIpaSubtitle: string;
  downloadApkTitle: string;
  downloadApkSubtitle: string;
  iosInstructionsTitle: string;
  iosInstructionsSubtitle: string;
  discordRedirectTitle: string;
  discordRedirectBody: string;
  discordOpenBtn: string;
}

export const translations: Record<Locale, Translation> = {
  en: {
    discordCta: "Join the Discord",
    back: "Back",
    heroTitle: "Run Lua anywhere.",
    heroSubtitle:
      "Write, save, and execute Lua scripts directly on your device with no extra setup. Your scripts and layout settings stay synced to the cloud across every install.",
    heroPrimaryCta: "Download Aetheric",
    heroSecondaryCta: "Explore features",
    capabilities: [
      {
        icon: "cloud",
        title: "Cloud saved",
        body: "Your scripts and settings are stored in the cloud, so they follow you across installs.",
      },
      {
        icon: "phone",
        title: "Ready out of the box",
        body: "Install Aetheric directly on your device with no jailbreak, root, or extra setup.",
      },
      {
        icon: "shrink",
        title: "Minimal footprint",
        body: "Stays hidden until you need it and gets out of your way.",
      },
    ],
    cloudTitle: "Your scripts follow you",
    cloudBody:
      "Everything you save, from scripts to layout settings, lives in the cloud. Reinstall or update and pick up right where you left off.",
    featuresTitle: "Everything included out of the box",
    featuresSubtitle: "Write, save, and run Lua without leaving the app.",
    features: [
      {
        icon: "code",
        title: "Lua editor",
        body: "Syntax highlighting, line numbers, auto-indentation, and one-tap clipboard execution.",
      },
      {
        icon: "save",
        title: "Saved scripts",
        body: "Store, search, and run your own scripts. They're saved to the cloud, so nothing gets lost.",
      },
      {
        icon: "compass",
        title: "Script hub",
        body: "Browse and filter community scripts directly inside the app and save them to Home.",
      },
      {
        icon: "layout",
        title: "Flexible layout",
        body: "Switch the sidebar between left and right, toggle compact icons, or drag the floating button.",
      },
      {
        icon: "terminal",
        title: "Console logs",
        body: "View live output and execution logs in-app with one-tap copy and clear controls.",
      },
      {
        icon: "clipboard",
        title: "Clipboard execution",
        body: "Run whatever script is copied to your clipboard without opening the editor first.",
      },
      {
        icon: "sliders",
        title: "Synced settings",
        body: "Your layout side, compact mode, and floating button position are saved to the cloud too.",
      },
      {
        icon: "swipe",
        title: "Swipe gestures",
        body: "Swipe to hide or reopen the sidebar, or lock the floating button to drag-only mode.",
      },
    ],
    platformsTitle: "Available on iOS and Android",
    platformsSubtitle: "Available on iOS and Android now. Windows support is on the way.",
    landingPlatforms: [
      {
        name: "iOS",
        logo: "https://cdn.troojin.com/aetheric/logos/apple.svg",
        note: "Download the .ipa and install it on your device.",
        available: true,
      },
      {
        name: "Android",
        logo: "https://cdn.troojin.com/aetheric/logos/android.svg",
        note: "Download the .apk and install it on your device.",
        available: true,
      },
      {
        name: "Windows",
        logo: "https://cdn.troojin.com/aetheric/logos/windows.svg",
        note: "Windows support is in development.",
        available: false,
      },
    ],
    faqTitle: "Details before you get started",
    faqs: [
      {
        q: "What is Aetheric?",
        a: "A Luau script executor with a built-in editor, script manager, Script Hub, and live console.",
      },
      {
        q: "Does this require a jailbreak or root?",
        a: "No. Aetheric runs directly on stock devices without jailbreak or root.",
      },
      {
        q: "Is Aetheric free?",
        a: "Yes, completely free with no key system.",
      },
      {
        q: "What scripts does it support?",
        a: "Most universal, admin, and UI scripts, including loadstring, HttpGet, file APIs, and closure/metatable hooks.",
      },
      {
        q: "Where do I find scripts?",
        a: "Open the Script Hub tab inside the app to search, preview, run, or save scripts directly.",
      },
      {
        q: "Where do I see errors or output?",
        a: "Check the Console tab in the menu for live print, warn, error, and system logs.",
      },
      {
        q: "How do updates work?",
        a: "Download the latest build when a new version drops and install it over your existing app to keep your saved scripts.",
      },
      {
        q: "Where are my scripts stored?",
        a: "Saved scripts and settings sync to the cloud, so they stay there if you reinstall.",
      },
    ],
    bottomTitle: "Ready to get Aetheric?",
    bottomSubtitle: "Download Aetheric and get started in seconds.",
    bottomCta: "Go to downloads",
    downloadTitle: "Download Aetheric",
    downloadSubtitle: "Select your platform below.",
    downloadPlatforms: [
      {
        id: "android",
        name: "Android",
        logo: "https://cdn.troojin.com/aetheric/logos/android.svg",
        note: "Download the .apk for Android.",
        available: true,
        cta: "Download",
      },
      {
        id: "ios",
        name: "iOS",
        logo: "https://cdn.troojin.com/aetheric/logos/apple.svg",
        note: "Download the .ipa for stock iOS.",
        available: true,
        cta: "Download",
      },
      {
        id: "windows",
        name: "Windows",
        logo: "https://cdn.troojin.com/aetheric/logos/windows.svg",
        note: "Windows build is in development.",
        available: false,
        cta: "In development",
      },
    ],
    iosModalTitle: "Install on iOS",
    androidModalTitle: "Install on Android",
    directInstallTitle: "Direct Install",
    directInstallSubtitle: "Install directly on your iOS device",
    downloadIpaTitle: "Download IPA",
    downloadIpaSubtitle: "Save the .ipa file to sideload",
    downloadApkTitle: "Download APK",
    downloadApkSubtitle: "Save the .apk file to install",
    iosInstructionsTitle: "Installation Instructions",
    iosInstructionsSubtitle: "View guides for sideloading apps",
    discordRedirectTitle: "Opening Discord",
    discordRedirectBody: "Taking you to the Aetheric Discord server.",
    discordOpenBtn: "Open Discord",
  },
  es: {
    discordCta: "Únete al Discord",
    back: "Volver",
    heroTitle: "Ejecuta Lua donde sea.",
    heroSubtitle:
      "Escribe, guarda y ejecuta scripts Lua directo en tu dispositivo sin configuración extra. Tus scripts y ajustes de diseño se sincronizan en la nube.",
    heroPrimaryCta: "Descargar Aetheric",
    heroSecondaryCta: "Ver funciones",
    capabilities: [
      {
        icon: "cloud",
        title: "Guardado en la nube",
        body: "Tus scripts y ajustes se guardan en la nube para que te sigan en cada instalación.",
      },
      {
        icon: "phone",
        title: "Listo para usar",
        body: "Instala Aetheric directo en tu dispositivo sin jailbreak, root ni pasos extra.",
      },
      {
        icon: "shrink",
        title: "Huella mínima",
        body: "Permanece oculto hasta que lo necesites y no estorba.",
      },
    ],
    cloudTitle: "Tus scripts te siguen",
    cloudBody:
      "Todo lo que guardas, desde scripts hasta ajustes de diseño, vive en la nube. Reinstala o actualiza y sigue donde lo dejaste.",
    featuresTitle: "Todo incluido de serie",
    featuresSubtitle: "Escribe, guarda y ejecuta Lua sin salir de la app.",
    features: [
      {
        icon: "code",
        title: "Editor Lua",
        body: "Resaltado de sintaxis, números de línea, auto-indentación y ejecución desde el portapapeles.",
      },
      {
        icon: "save",
        title: "Scripts guardados",
        body: "Guarda, busca y ejecuta tus propios scripts en la nube para no perder nada.",
      },
      {
        icon: "compass",
        title: "Script hub",
        body: "Explora y filtra scripts de la comunidad dentro de la app y guárdalos en Inicio.",
      },
      {
        icon: "layout",
        title: "Diseño flexible",
        body: "Cambia la barra lateral de lado, activa iconos compactos o arrastra el botón flotante.",
      },
      {
        icon: "terminal",
        title: "Registros de consola",
        body: "Consulta la salida y los logs en tiempo real con controles para copiar y limpiar.",
      },
      {
        icon: "clipboard",
        title: "Ejecución rápida",
        body: "Ejecuta cualquier script copiado en tu portapapeles sin abrir el editor.",
      },
      {
        icon: "sliders",
        title: "Ajustes sincronizados",
        body: "Tu diseño, modo compacto y posición del botón también se guardan en la nube.",
      },
      {
        icon: "swipe",
        title: "Gestos táctiles",
        body: "Desliza para ocultar o abrir la barra lateral, o bloquea el botón flotante para solo arrastrar.",
      },
    ],
    platformsTitle: "Disponible en iOS y Android",
    platformsSubtitle: "Disponible en iOS y Android ahora. Soporte para Windows en camino.",
    landingPlatforms: [
      {
        name: "iOS",
        logo: "https://cdn.troojin.com/aetheric/logos/apple.svg",
        note: "Descarga el .ipa e instálalo en tu dispositivo.",
        available: true,
      },
      {
        name: "Android",
        logo: "https://cdn.troojin.com/aetheric/logos/android.svg",
        note: "Descarga el .apk e instálalo en tu dispositivo.",
        available: true,
      },
      {
        name: "Windows",
        logo: "https://cdn.troojin.com/aetheric/logos/windows.svg",
        note: "El soporte para Windows está en desarrollo.",
        available: false,
      },
    ],
    faqTitle: "Detalles antes de empezar",
    faqs: [
      {
        q: "¿Qué es Aetheric?",
        a: "Un ejecutor de scripts Luau con editor integrado, gestor de scripts, Script Hub y consola en vivo.",
      },
      {
        q: "¿Requiere jailbreak o root?",
        a: "No. Aetheric funciona directo en dispositivos de fábrica sin jailbreak ni root.",
      },
      {
        q: "¿Aetheric es gratis?",
        a: "Sí, completamente gratis y sin sistema de llaves.",
      },
      {
        q: "¿Qué scripts soporta?",
        a: "La mayoría de scripts universales, admin y UI, incluyendo loadstring, HttpGet, APIs de archivos y hooks.",
      },
      {
        q: "¿Dónde encuentro scripts?",
        a: "Abre la pestaña Script Hub en la app para buscar, previsualizar, ejecutar o guardar scripts.",
      },
      {
        q: "¿Dónde veo errores o salida?",
        a: "Revisa la pestaña Consola en el menú para ver print, warn, error y logs del sistema en vivo.",
      },
      {
        q: "¿Cómo funcionan las actualizaciones?",
        a: "Descarga la nueva versión e instálala encima de la app actual para conservar tus scripts guardados.",
      },
      {
        q: "¿Dónde se guardan mis scripts?",
        a: "Los scripts y ajustes se sincronizan en la nube, así que permanecen si reinstalas.",
      },
    ],
    bottomTitle: "¿Listo para usar Aetheric?",
    bottomSubtitle: "Descarga Aetheric y empieza en segundos.",
    bottomCta: "Ir a descargas",
    downloadTitle: "Descargar Aetheric",
    downloadSubtitle: "Selecciona tu plataforma abajo.",
    downloadPlatforms: [
      {
        id: "android",
        name: "Android",
        logo: "https://cdn.troojin.com/aetheric/logos/android.svg",
        note: "Descarga el .apk para Android.",
        available: true,
        cta: "Descargar",
      },
      {
        id: "ios",
        name: "iOS",
        logo: "https://cdn.troojin.com/aetheric/logos/apple.svg",
        note: "Descarga el .ipa para iOS.",
        available: true,
        cta: "Descargar",
      },
      {
        id: "windows",
        name: "Windows",
        logo: "https://cdn.troojin.com/aetheric/logos/windows.svg",
        note: "La versión de Windows está en desarrollo.",
        available: false,
        cta: "En desarrollo",
      },
    ],
    iosModalTitle: "Instalar en iOS",
    androidModalTitle: "Instalar en Android",
    directInstallTitle: "Instalación directa",
    directInstallSubtitle: "Instala directo en tu dispositivo iOS",
    downloadIpaTitle: "Descargar IPA",
    downloadIpaSubtitle: "Guarda el archivo .ipa para instalarlo",
    downloadApkTitle: "Descargar APK",
    downloadApkSubtitle: "Guarda el archivo .apk para instalarlo",
    iosInstructionsTitle: "Instrucciones de instalación",
    iosInstructionsSubtitle: "Consulta las guías para instalar aplicaciones",
    discordRedirectTitle: "Abriendo Discord",
    discordRedirectBody: "Redirigiendo al servidor de Discord de Aetheric.",
    discordOpenBtn: "Abrir Discord",
  },
  fr: {
    discordCta: "Rejoindre Discord",
    back: "Retour",
    heroTitle: "Exécutez Lua partout.",
    heroSubtitle:
      "Écrivez, enregistrez et exécutez des scripts Lua directement sur votre appareil sans configuration complexe. Vos scripts et réglages restent synchronisés dans le cloud.",
    heroPrimaryCta: "Télécharger Aetheric",
    heroSecondaryCta: "Voir les fonctions",
    capabilities: [
      {
        icon: "cloud",
        title: "Sauvegarde cloud",
        body: "Vos scripts et réglages sont stockés dans le cloud et vous suivent à chaque installation.",
      },
      {
        icon: "phone",
        title: "Prêt à l'emploi",
        body: "Installez Aetheric directement sur votre appareil sans jailbreak, root ni étape supplémentaire.",
      },
      {
        icon: "shrink",
        title: "Empreinte minimale",
        body: "Reste discret jusqu'à ce que vous en ayez besoin.",
      },
    ],
    cloudTitle: "Vos scripts vous suivent",
    cloudBody:
      "Tout ce que vous enregistrez, des scripts aux réglages de mise en page, reste dans le cloud. Réinstallez ou mettez à jour sans rien perdre.",
    featuresTitle: "Tout est inclus par défaut",
    featuresSubtitle: "Écrivez, sauvegardez et exécutez Lua sans quitter l'application.",
    features: [
      {
        icon: "code",
        title: "Éditeur Lua",
        body: "Coloration syntaxique, numéros de ligne, indentation auto et exécution depuis le presse-papiers.",
      },
      {
        icon: "save",
        title: "Scripts enregistrés",
        body: "Stockez, recherchez et lancez vos scripts sauvegardés dans le cloud.",
      },
      {
        icon: "compass",
        title: "Script hub",
        body: "Parcourez et filtrez les scripts de la communauté dans l'app et enregistrez-les.",
      },
      {
        icon: "layout",
        title: "Interface flexible",
        body: "Basculez la barre latérale à gauche ou à droite, activez le mode compact ou déplacez le bouton.",
      },
      {
        icon: "terminal",
        title: "Journaux console",
        body: "Consultez la sortie en direct avec copie et effacement en un geste.",
      },
      {
        icon: "clipboard",
        title: "Presse-papiers",
        body: "Exécutez le script copié sans ouvrir l'éditeur.",
      },
      {
        icon: "sliders",
        title: "Réglages synchronisés",
        body: "Votre disposition, mode compact et position du bouton sont aussi sauvegardés.",
      },
      {
        icon: "swipe",
        title: "Gestes tactiles",
        body: "Glissez pour masquer ou rouvrir le menu, ou verrouillez le bouton en mode glisser.",
      },
    ],
    platformsTitle: "Disponible sur iOS et Android",
    platformsSubtitle: "Disponible sur iOS et Android maintenant. Windows arrive bientôt.",
    landingPlatforms: [
      {
        name: "iOS",
        logo: "https://cdn.troojin.com/aetheric/logos/apple.svg",
        note: "Téléchargez le .ipa et installez-le sur votre appareil.",
        available: true,
      },
      {
        name: "Android",
        logo: "https://cdn.troojin.com/aetheric/logos/android.svg",
        note: "Téléchargez l'.apk et installez-le sur votre appareil.",
        available: true,
      },
      {
        name: "Windows",
        logo: "https://cdn.troojin.com/aetheric/logos/windows.svg",
        note: "Le support Windows est en cours de développement.",
        available: false,
      },
    ],
    faqTitle: "Détails avant de commencer",
    faqs: [
      {
        q: "Qu'est-ce qu'Aetheric ?",
        a: "Un exécuteur de scripts Luau avec éditeur intégré, gestionnaire de scripts, Script Hub et console en direct.",
      },
      {
        q: "Faut-il un jailbreak ou un root ?",
        a: "Non. Aetheric fonctionne directement sur les appareils d'origine.",
      },
      {
        q: "Aetheric est-il gratuit ?",
        a: "Oui, entièrement gratuit et sans système de clé.",
      },
      {
        q: "Quels scripts sont compatibles ?",
        a: "La plupart des scripts universels, admin et UI, y compris loadstring, HttpGet et les APIs de fichiers.",
      },
      {
        q: "Où trouver des scripts ?",
        a: "Ouvrez l'onglet Script Hub dans l'app pour chercher, prévisualiser, lancer ou sauvegarder des scripts.",
      },
      {
        q: "Où voir les erreurs ou sorties ?",
        a: "Consultez l'onglet Console dans le menu pour les logs print, warn et error en direct.",
      },
      {
        q: "Comment fonctionnent les mises à jour ?",
        a: "Téléchargez la nouvelle version et installez-la par-dessus l'app existante pour garder vos scripts.",
      },
      {
        q: "Où sont stockés mes scripts ?",
        a: "Vos scripts et réglages sont synchronisés dans le cloud.",
      },
    ],
    bottomTitle: "Prêt à essayer Aetheric ?",
    bottomSubtitle: "Téléchargez Aetheric et démarrez en quelques secondes.",
    bottomCta: "Aller aux téléchargements",
    downloadTitle: "Télécharger Aetheric",
    downloadSubtitle: "Choisissez votre plateforme ci-dessous.",
    downloadPlatforms: [
      {
        id: "android",
        name: "Android",
        logo: "https://cdn.troojin.com/aetheric/logos/android.svg",
        note: "Téléchargez l'.apk pour Android.",
        available: true,
        cta: "Télécharger",
      },
      {
        id: "ios",
        name: "iOS",
        logo: "https://cdn.troojin.com/aetheric/logos/apple.svg",
        note: "Téléchargez le .ipa pour iOS.",
        available: true,
        cta: "Télécharger",
      },
      {
        id: "windows",
        name: "Windows",
        logo: "https://cdn.troojin.com/aetheric/logos/windows.svg",
        note: "La version Windows est en développement.",
        available: false,
        cta: "En développement",
      },
    ],
    iosModalTitle: "Installer sur iOS",
    androidModalTitle: "Installer sur Android",
    directInstallTitle: "Installation directe",
    directInstallSubtitle: "Installer directement sur votre appareil iOS",
    downloadIpaTitle: "Télécharger l'IPA",
    downloadIpaSubtitle: "Enregistrer le fichier .ipa",
    downloadApkTitle: "Télécharger l'APK",
    downloadApkSubtitle: "Enregistrer le fichier .apk",
    iosInstructionsTitle: "Instructions d'installation",
    iosInstructionsSubtitle: "Consulter les guides d'installation",
    discordRedirectTitle: "Ouverture de Discord",
    discordRedirectBody: "Redirection vers le serveur Discord d'Aetheric.",
    discordOpenBtn: "Ouvrir Discord",
  },
  pt: {
    discordCta: "Entrar no Discord",
    back: "Voltar",
    heroTitle: "Execute Lua em qualquer lugar.",
    heroSubtitle:
      "Escreva, salve e execute scripts Lua direto no seu dispositivo sem configuração extra. Seus scripts e ajustes ficam sincronizados na nuvem.",
    heroPrimaryCta: "Baixar Aetheric",
    heroSecondaryCta: "Ver recursos",
    capabilities: [
      {
        icon: "cloud",
        title: "Salvo na nuvem",
        body: "Seus scripts e configurações ficam na nuvem e acompanham você em cada instalação.",
      },
      {
        icon: "phone",
        title: "Pronto para usar",
        body: "Instale o Aetheric direto no seu dispositivo sem jailbreak, root ou etapas extras.",
      },
      {
        icon: "shrink",
        title: "Leve e discreto",
        body: "Fica oculto até você precisar e não atrapalha.",
      },
    ],
    cloudTitle: "Seus scripts seguem você",
    cloudBody:
      "Tudo o que você salva, de scripts a ajustes de layout, fica na nuvem. Reinstale ou atualize e continue de onde parou.",
    featuresTitle: "Tudo incluído de fábrica",
    featuresSubtitle: "Escreva, salve e execute Lua sem sair do app.",
    features: [
      {
        icon: "code",
        title: "Editor Lua",
        body: "Destaque de sintaxe, números de linha, auto-indentação e execução pela área de transferência.",
      },
      {
        icon: "save",
        title: "Scripts salvos",
        body: "Guarde, pesquise e execute seus scripts salvos na nuvem.",
      },
      {
        icon: "compass",
        title: "Script hub",
        body: "Explore e filtre scripts da comunidade no app e salve no Início.",
      },
      {
        icon: "layout",
        title: "Layout flexível",
        body: "Alterne a barra lateral entre esquerda e direita, use modo compacto ou mova o botão flutuante.",
      },
      {
        icon: "terminal",
        title: "Logs do console",
        body: "Veja saídas e logs em tempo real com controles para copiar e limpar.",
      },
      {
        icon: "clipboard",
        title: "Execução rápida",
        body: "Execute qualquer script copiado sem precisar abrir o editor.",
      },
      {
        icon: "sliders",
        title: "Ajustes sincronizados",
        body: "Seu layout, modo compacto e posição do botão também são salvos na nuvem.",
      },
      {
        icon: "swipe",
        title: "Gestos de deslizar",
        body: "Deslize para ocultar ou abrir a barra lateral, ou trave o botão só para arrastar.",
      },
    ],
    platformsTitle: "Disponível no iOS e Android",
    platformsSubtitle: "Disponível no iOS e Android agora. Suporte para Windows a caminho.",
    landingPlatforms: [
      {
        name: "iOS",
        logo: "https://cdn.troojin.com/aetheric/logos/apple.svg",
        note: "Baixe o .ipa e instale no seu dispositivo.",
        available: true,
      },
      {
        name: "Android",
        logo: "https://cdn.troojin.com/aetheric/logos/android.svg",
        note: "Baixe o .apk e instale no seu dispositivo.",
        available: true,
      },
      {
        name: "Windows",
        logo: "https://cdn.troojin.com/aetheric/logos/windows.svg",
        note: "Suporte para Windows está em desenvolvimento.",
        available: false,
      },
    ],
    faqTitle: "Detalhes antes de começar",
    faqs: [
      {
        q: "O que é o Aetheric?",
        a: "Um executor de scripts Luau com editor integrado, gerenciador de scripts, Script Hub e console ao vivo.",
      },
      {
        q: "Precisa de jailbreak ou root?",
        a: "Não. O Aetheric roda direto em dispositivos originais sem jailbreak ou root.",
      },
      {
        q: "O Aetheric é gratuito?",
        a: "Sim, totalmente gratuito e sem sistema de key.",
      },
      {
        q: "Quais scripts ele suporta?",
        a: "A maioria dos scripts universais, admin e UI, incluindo loadstring, HttpGet e APIs de arquivos.",
      },
      {
        q: "Onde encontro scripts?",
        a: "Abra a aba Script Hub no app para buscar, visualizar, executar ou salvar scripts.",
      },
      {
        q: "Onde vejo erros ou saída?",
        a: "Confira a aba Console no menu para logs ao vivo de print, warn, error e sistema.",
      },
      {
        q: "Como funcionam as atualizações?",
        a: "Baixe a nova versão e instale por cima do app atual para manter seus scripts salvos.",
      },
      {
        q: "Onde meus scripts ficam salvos?",
        a: "Scripts e ajustes são sincronizados na nuvem.",
      },
    ],
    bottomTitle: "Pronto para usar o Aetheric?",
    bottomSubtitle: "Baixe o Aetheric e comece em segundos.",
    bottomCta: "Ir para downloads",
    downloadTitle: "Baixar Aetheric",
    downloadSubtitle: "Selecione sua plataforma abaixo.",
    downloadPlatforms: [
      {
        id: "android",
        name: "Android",
        logo: "https://cdn.troojin.com/aetheric/logos/android.svg",
        note: "Baixe o .apk para Android.",
        available: true,
        cta: "Baixar",
      },
      {
        id: "ios",
        name: "iOS",
        logo: "https://cdn.troojin.com/aetheric/logos/apple.svg",
        note: "Baixe o .ipa para iOS.",
        available: true,
        cta: "Baixar",
      },
      {
        id: "windows",
        name: "Windows",
        logo: "https://cdn.troojin.com/aetheric/logos/windows.svg",
        note: "A versão Windows está em desenvolvimento.",
        available: false,
        cta: "Em desenvolvimento",
      },
    ],
    iosModalTitle: "Instalar no iOS",
    androidModalTitle: "Instalar no Android",
    directInstallTitle: "Instalação direta",
    directInstallSubtitle: "Instale direto no seu dispositivo iOS",
    downloadIpaTitle: "Baixar IPA",
    downloadIpaSubtitle: "Salvar o arquivo .ipa para sideload",
    downloadApkTitle: "Baixar APK",
    downloadApkSubtitle: "Salvar o arquivo .apk para instalar",
    iosInstructionsTitle: "Instruções de instalação",
    iosInstructionsSubtitle: "Veja os guias para instalar aplicativos",
    discordRedirectTitle: "Abrindo Discord",
    discordRedirectBody: "Redirecionando para o servidor Discord do Aetheric.",
    discordOpenBtn: "Abrir Discord",
  },
  de: {
    discordCta: "Discord beitreten",
    back: "Zurück",
    heroTitle: "Lua überall ausführen.",
    heroSubtitle:
      "Schreibe, speichere und führe Lua-Skripte direkt auf deinem Gerät ohne extra Einrichtung aus. Deine Skripte und Einstellungen bleiben in der Cloud synchronisiert.",
    heroPrimaryCta: "Aetheric laden",
    heroSecondaryCta: "Funktionen ansehen",
    capabilities: [
      {
        icon: "cloud",
        title: "Cloud-Speicher",
        body: "Deine Skripte und Einstellungen bleiben in der Cloud und folgen dir bei jeder Installation.",
      },
      {
        icon: "phone",
        title: "Sofort einsatzbereit",
        body: "Installiere Aetheric direkt auf deinem Gerät ohne Jailbreak, Root oder Umwege.",
      },
      {
        icon: "shrink",
        title: "Minimaler Fußabdruck",
        body: "Bleibt verborgen, bis du es brauchst.",
      },
    ],
    cloudTitle: "Deine Skripte folgen dir",
    cloudBody:
      "Alles, was du speicherst, von Skripten bis zu Layout-Einstellungen, liegt in der Cloud. Einfach neu installieren und direkt weitermachen.",
    featuresTitle: "Alles direkt integriert",
    featuresSubtitle: "Lua schreiben, speichern und ausführen, ohne die App zu verlassen.",
    features: [
      {
        icon: "code",
        title: "Lua-Editor",
        body: "Syntax-Highlighting, Zeilennummern, Auto-Einrückung und Ausführung aus der Zwischenablage.",
      },
      {
        icon: "save",
        title: "Gespeicherte Skripte",
        body: "Speichere, durchsuche und starte deine eigenen Skripte sicher in der Cloud.",
      },
      {
        icon: "compass",
        title: "Script-Hub",
        body: "Durchsuche Community-Skripte direkt in der App und speichere sie lokal.",
      },
      {
        icon: "layout",
        title: "Flexibles Layout",
        body: "Wechsle die Seitenleiste zwischen links und rechts, nutze kompakte Icons oder verschiebe den Button.",
      },
      {
        icon: "terminal",
        title: "Konsolen-Logs",
        body: "Sieh Live-Ausgaben und Logs direkt in der App mit Ein-Klick-Kopieren und Leeren.",
      },
      {
        icon: "clipboard",
        title: "Zwischenablage",
        body: "Führe kopierte Skripte direkt aus, ohne den Editor zu öffnen.",
      },
      {
        icon: "sliders",
        title: "Synchronisierte Settings",
        body: "Dein Layout, Kompaktmodus und die Button-Position werden ebenfalls in der Cloud gespeichert.",
      },
      {
        icon: "swipe",
        title: "Wischgesten",
        body: "Wische zum Ein- oder Ausblenden der Seitenleiste oder sperre den Button fürs Ziehen.",
      },
    ],
    platformsTitle: "Für iOS und Android verfügbar",
    platformsSubtitle: "Jetzt für iOS und Android verfügbar. Windows folgt bald.",
    landingPlatforms: [
      {
        name: "iOS",
        logo: "https://cdn.troojin.com/aetheric/logos/apple.svg",
        note: "Lade die .ipa herunter und installiere sie auf deinem Gerät.",
        available: true,
      },
      {
        name: "Android",
        logo: "https://cdn.troojin.com/aetheric/logos/android.svg",
        note: "Lade die .apk herunter und installiere sie auf deinem Gerät.",
        available: true,
      },
      {
        name: "Windows",
        logo: "https://cdn.troojin.com/aetheric/logos/windows.svg",
        note: "Windows-Unterstützung befindet sich in Entwicklung.",
        available: false,
      },
    ],
    faqTitle: "Details vor dem Start",
    faqs: [
      {
        q: "Was ist Aetheric?",
        a: "Ein Luau-Skript-Executor mit integriertem Editor, Skript-Manager, Script-Hub und Live-Konsole.",
      },
      {
        q: "Braucht man Jailbreak oder Root?",
        a: "Nein. Aetheric läuft direkt auf Standard-Geräten ohne Jailbreak oder Root.",
      },
      {
        q: "Ist Aetheric kostenlos?",
        a: "Ja, komplett kostenlos und ohne Key-System.",
      },
      {
        q: "Welche Skripte werden unterstützt?",
        a: "Die meisten Universal-, Admin- und UI-Skripte inklusive loadstring, HttpGet und Datei-APIs.",
      },
      {
        q: "Wo finde ich Skripte?",
        a: "Öffne den Script-Hub-Tab in der App, um Skripte zu suchen, anzusehen, zu starten oder zu speichern.",
      },
      {
        q: "Wo sehe ich Fehler oder Ausgaben?",
        a: "Im Konsole-Tab im Menü findest du Live-Logs für print, warn, error und Systemmeldungen.",
      },
      {
        q: "Wie funktionieren Updates?",
        a: "Lade bei neuen Versionen den aktuellen Build herunter und installiere ihn über die bestehende App.",
      },
      {
        q: "Wo werden meine Skripte gespeichert?",
        a: "Gespeicherte Skripte und Einstellungen werden in der Cloud synchronisiert.",
      },
    ],
    bottomTitle: "Bereit für Aetheric?",
    bottomSubtitle: "Lade Aetheric herunter und starte in Sekunden.",
    bottomCta: "Zu den Downloads",
    downloadTitle: "Aetheric laden",
    downloadSubtitle: "Wähle unten deine Plattform.",
    downloadPlatforms: [
      {
        id: "android",
        name: "Android",
        logo: "https://cdn.troojin.com/aetheric/logos/android.svg",
        note: "Lade die .apk für Android herunter.",
        available: true,
        cta: "Herunterladen",
      },
      {
        id: "ios",
        name: "iOS",
        logo: "https://cdn.troojin.com/aetheric/logos/apple.svg",
        note: "Lade die .ipa für iOS herunter.",
        available: true,
        cta: "Herunterladen",
      },
      {
        id: "windows",
        name: "Windows",
        logo: "https://cdn.troojin.com/aetheric/logos/windows.svg",
        note: "Windows-Build befindet sich in Entwicklung.",
        available: false,
        cta: "In Entwicklung",
      },
    ],
    iosModalTitle: "Auf iOS installieren",
    androidModalTitle: "Auf Android installieren",
    directInstallTitle: "Direktinstallation",
    directInstallSubtitle: "Direkt auf deinem iOS-Gerät installieren",
    downloadIpaTitle: "IPA herunterladen",
    downloadIpaSubtitle: ".ipa-Datei zum Sideloaden speichern",
    downloadApkTitle: "APK herunterladen",
    downloadApkSubtitle: ".apk-Datei zum Installieren speichern",
    iosInstructionsTitle: "Installationsanleitung",
    iosInstructionsSubtitle: "Anleitungen zum Seitenladen anzeigen",
    discordRedirectTitle: "Discord wird geöffnet",
    discordRedirectBody: "Weiterleitung zum Aetheric-Discord-Server.",
    discordOpenBtn: "Discord öffnen",
  },
};

export function detectLocale(): Locale {
  if (typeof navigator === "undefined") return "en";
  const lang = navigator.language.slice(0, 2).toLowerCase();
  if (lang === "es" || lang === "fr" || lang === "pt" || lang === "de") {
    return lang;
  }
  return "en";
}
