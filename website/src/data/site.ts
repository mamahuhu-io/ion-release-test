export type Locale = "zh" | "en";
export const languages: Locale[] = ["en", "zh"];
export const href = (locale: Locale, path = "") =>
  `${locale === "zh" ? "/zh" : ""}/${path}`.replace(/\/$/, "") || "/";
export const labels = {
  zh: {
    home: "首页",
    docs: "文档",
    releases: "版本记录",
    support: "支持",
    download: "获取 Ion",
    privacy: "隐私政策",
    openSource: "开源声明",
    skip: "跳到主要内容",
    menu: "导航菜单",
    tagline: "终端、SSH 与远程文件。",
  },
  en: {
    home: "Home",
    docs: "Docs",
    releases: "Release notes",
    support: "Support",
    download: "Get Ion",
    privacy: "Privacy",
    openSource: "Open source",
    skip: "Skip to content",
    menu: "Navigation menu",
    tagline: "Terminal, SSH, and remote files.",
  },
};
type Download = {
  label: Record<Locale, string>;
  url: `https://${string}`;
  version?: string;
  sha256?: string;
};

interface Platform {
  id: string;
  name: string;
  summary: Record<Locale, string>;
  systems: string;
  guide: string;
  downloads: readonly Download[];
}

// Add a download here once its public URL and matching artifact are verified.
export const platforms: readonly Platform[] = [
  {
    id: "macos",
    name: "macOS",
    summary: {
      zh: "在同一工作区使用本地终端、SSH 和 SFTP，按习惯调整主题与字体。",
      en: "Use your local shell, SSH, and SFTP in one workspace, with themes and fonts you can make your own.",
    },
    systems: "macOS 13+ · Apple Silicon / Intel",
    guide: "macos",
    downloads: [],
  },
  {
    id: "windows",
    name: "Windows",
    summary: {
      zh: "从 PowerShell 等本地 Shell 切换到远程主机，浏览、传输和比较文件。",
      en: "Move from PowerShell or another local shell to remote hosts, then browse, transfer, and compare files.",
    },
    systems: "Windows 11 · ARM64 / x64",
    guide: "windows",
    downloads: [],
  },
  {
    id: "ios",
    name: "iPhone & iPad",
    summary: {
      zh: "从手机或平板连接 SSH 主机，用适合触屏的终端查看日志和执行命令。",
      en: "Connect to SSH hosts from your phone or tablet, with a terminal designed for touch.",
    },
    systems: "iOS / iPadOS 17+",
    guide: "ios",
    downloads: [],
  },
  {
    id: "android",
    name: "Android",
    summary: {
      zh: "预览版远程 SSH 客户端，支持加密保险库和 WebDAV 同步；通过同签名 APK 手动升级。",
      en: "Preview remote SSH client with an encrypted vault and WebDAV sync; upgrades use a compatible signed APK.",
    },
    systems: "Android 9+ · ARM64 / x86_64",
    guide: "android",
    downloads: [],
  },
];
