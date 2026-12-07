import Foundation

/// Independently reviewed smoke strings, shared by native and standalone tests.
enum LocalizationExpectations {
    static let keys = [
        "Language", "Settings saved.", "已连接", "skipped", "conflicts", "Development",
        "终端会话", "Get %1$@ from %2$@", "正在连接 %1$@",
    ]

    static let translations: [String: [String]] = [
        "en": ["Language", "Settings saved.", "Connected", "skipped", "conflicts", "Development",
               "Terminal Sessions", "Get %1$@ from %2$@", "Connecting to %1$@"],
        "zh-Hans": ["语言", "设置已保存。", "已连接", "已跳过", "冲突", "开发环境",
                    "终端会话", "从 %2$@ 获取 %1$@", "正在连接 %1$@"],
        "ja": ["言語", "設定を保存しました。", "接続済み", "スキップ", "競合", "開発環境",
               "ターミナルセッション", "%2$@ から %1$@ を取得", "%1$@ に接続中"],
        "zh-Hant": ["語言", "設定已儲存。", "已連線", "已略過", "衝突", "開發環境",
                    "終端機工作階段", "從 %2$@ 取得 %1$@", "正在連線 %1$@"],
        "de": ["Sprache", "Einstellungen gespeichert.", "Verbunden", "übersprungen", "Konflikte",
               "Entwicklungsumgebung", "Terminalsitzungen", "%1$@ von %2$@ abrufen",
               "Verbindung mit %1$@ wird hergestellt"],
        "fr": ["Langue", "Paramètres enregistrés.", "Connecté", "ignorés", "conflits",
               "Environnement de développement", "Sessions de terminal", "Obtenir %1$@ depuis %2$@",
               "Connexion à %1$@"],
        "es": ["Idioma", "Configuración guardada.", "Conectado", "omitidos", "conflictos",
               "Entorno de desarrollo", "Sesiones de terminal", "Obtener %1$@ de %2$@", "Conectando a %1$@"],
        "pt-BR": ["Idioma", "Configurações salvas.", "Conectado", "ignorados", "conflitos",
                  "Ambiente de desenvolvimento", "Sessões de terminal", "Obter %1$@ de %2$@", "Conectando a %1$@"],
        "ko": ["언어", "설정을 저장했습니다.", "연결됨", "건너뜀", "충돌", "개발 환경",
               "터미널 세션", "%2$@에서 %1$@ 가져오기", "%1$@에 연결 중"],
        "ru": ["Язык", "Настройки сохранены.", "Подключено", "пропущено", "конфликты",
               "Среда разработки", "Сеансы терминала", "Получить %1$@ из %2$@", "Подключение к %1$@"],
    ]

    static func table(for language: String) -> [String: String] {
        let values = translations[language]!
        precondition(values.count == keys.count)
        return Dictionary(uniqueKeysWithValues: zip(keys, values))
    }
}
