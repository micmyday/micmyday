import Foundation

/// Interface text, in the language the app is running in.
///
/// The English text is the key. A text this language has no translation for
/// comes back as it was written, so a missing entry shows English rather than
/// nothing, and English itself needs no entry at all.
///
/// It takes the kind of value `String(localized:)` takes, rather than a
/// `String`, so that Xcode finds every text passed here when it gathers the
/// strings for the catalogue, and so that a number written into a text is put
/// the way the language writes numbers.
///
/// Not for text that is also an identity: a setting's stored value, a name
/// kept in the usage counters, an anchor the settings search scrolls to. Those
/// stay as written and are translated, if at all, where they are shown.
func L(_ text: String.LocalizationValue) -> String {
    String(localized: text)
}

/// The same, for a text that reaches the interface in a variable.
///
/// A settings card's heading is the example: written once in English, it is
/// what the card shows and also the name the settings search knows the card
/// by, so the English stays where it is used as a name and is translated only
/// here, on its way to the screen.
func L(key: String) -> String {
    String(localized: String.LocalizationValue(key))
}
