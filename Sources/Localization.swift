import Foundation

private let chinese = Bundle.preferredLocalizations(from:["en","zh-Hans"], forPreferences:Locale.preferredLanguages).first == "zh-Hans"

func L(_ zh: String, _ en: String) -> String {
    chinese ? zh : en
}
