<p align="center"><img src="docs/icon.png" width="128" alt="NetPriority icon"></p>

<h1 align="center">NetPriority</h1>

<p align="center">
Choose which network your computer uses first: <b>Wi-Fi or Ethernet</b>, with one click.<br>
macOS (Apple Silicon + Intel) · Windows 10/11
</p>

---

## 🇬🇷 Τι κάνει

Όταν έχεις ταυτόχρονα **Wi-Fi και καλώδιο (Ethernet)**, το λειτουργικό διαλέγει μόνο του ποιο θα χρησιμοποιήσει για internet.
Το NetPriority σου επιτρέπει να το διαλέξεις εσύ:

- **Wi-Fi πρώτα / Ethernet πρώτα** με ένα κλικ. Το άλλο μένει ως εφεδρικό: αν πέσει το πρώτο, περνάει αυτόματα στο δεύτερο.
- **Δική σου σειρά**: σύρε τις κάρτες (macOS) ή χρησιμοποίησε τα βελάκια ↑ ↓.
- **Ζωντανή κατάσταση**: ποιο δίκτυο χρησιμοποιείται τώρα, IP, αν είναι συνδεδεμένο το καλώδιο.
- **Ping**: μετράει την καθυστέρηση σε κάθε δίκτυο ξεχωριστά, για να δεις ποιο είναι πιο γρήγορο.
- **Menu bar** (macOS): γρήγορη εναλλαγή από το πάνω μενού, χωρίς να ανοίξεις παράθυρο.
- **Άνοιγμα στην εκκίνηση** (macOS, από Ρυθμίσεις ⌘,).
- Σχέδιο **Liquid Glass** σε macOS 26+ (σε macOS 14/15 χρησιμοποιεί materials).

### Εγκατάσταση: macOS
1. Κατέβασε το `NetPriority-macOS.zip` από τα [Releases](../../releases/latest) και βάλε το `NetPriority.app` στο **Applications**.
2. Η εφαρμογή δεν είναι υπογεγραμμένη από Apple, οπότε την πρώτη φορά τρέξε στο Terminal:
   ```bash
   xattr -dr com.apple.quarantine /Applications/NetPriority.app
   ```
   (ή δεξί κλικ → Άνοιγμα).
3. Κάθε αλλαγή σειράς ζητάει τον κωδικό διαχειριστή (απαιτείται από το macOS).

### Εγκατάσταση: Windows
1. Κατέβασε το `NetPriority-Windows.zip` και αποσυμπίεσέ το.
2. Διπλό κλικ στο **`NetPriority.cmd`** και πάτα **Ναι** στο UAC.

---

## 🇬🇧 English

NetPriority lets you pick whether **Wi-Fi or Ethernet** is preferred when both are connected; the other one stays as automatic fallback.

| | macOS | Windows |
|---|---|---|
| How | `networksetup -ordernetworkservices` (service order) | Interface metric (`Set-NetIPInterface -InterfaceMetric`) |
| UI | SwiftUI, Liquid Glass on macOS 26, menu bar extra | PowerShell + WPF glass-style window |
| Needs | macOS 14+, admin password per change | Windows 10/11, admin (UAC) |
| Reset | drag back / reorder | **Αυτόματο** button restores Windows' automatic metrics |

### Build from source (macOS)
```bash
./macos/build.sh          # → dist/NetPriority.app (universal: arm64 + x86_64)
swift scripts/make-icon.swift   # regenerate the icon (optional)
```
Only Xcode Command Line Tools are needed. The code avoids SwiftUI macros so it compiles with plain `swiftc`.

Pushing a tag `v*` builds both versions on GitHub Actions and attaches them to a release.

## License
MIT
