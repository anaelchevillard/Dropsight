# Dropsight

*[English version](README.md)*

Dropsight écoute la musique qui passe, la comprend (tempo, mesures, montées, drops, changements de morceau, style) et transforme la pièce en show de club sur des contrôleurs LED [WLED](https://kno.wled.ge) et des projecteurs DMX. C'est une app macOS, et un serveur pour Linux, un Raspberry Pi ou Windows qui se pilote depuis un navigateur.

Elle est faite pour les DJ et les soirées : elle suit un set joué dans rekordbox, Serato ou n'importe quoi d'autre, voit venir le drop, et l'éclaire.

> **Fait avec l'IA.** Le code, l'analyse musicale et les traductions de Dropsight ont été écrits avec [Claude Code](https://claude.com/claude-code) (Anthropic), guidé et testé par son auteur sur de vraies LEDs.

## Ce qu'elle fait

- **Écoute n'importe quelle source** : tout le Mac, une app (Spotify, rekordbox, un navigateur…), ou un fichier audio analysé à l'avance. Pas besoin de micro (process taps Core Audio).
- **Comprend la musique** : tempo et temps (réseau de neurones [Beat This!](https://github.com/CPJKU/beat_this)), le 1er temps de la mesure, intro / couplet / refrain / montée / drop / break, faux drops, changements de morceau dans un mix, style ([Discogs-EffNet](https://essentia.upf.edu/models.html), 400 styles).
- **Bibliothèque DJ** : indique une fois ton dossier de musique ; chaque morceau est analysé (parties, drops, empreinte du son). Quand l'un d'eux passe, depuis n'importe quel logiciel ou une clé USB sur des CDJ, il est reconnu au son et ses drops sont connus à l'avance.
- **Ableton Link** : suit le tempo, les temps et la mesure de rekordbox, Serato ou Ableton sur le même réseau.
- **Éclaire comme un ingé lumière** : environ 45 scènes, une par moment du morceau, danser dans le noir (la pièce reste surtout noire, pleine puissance gardée pour les grands moments), harmonies de couleurs (monotone, duos et trios proches ou contrastés), strobe pour la fin des montées et les drops, un mega drop rare.
- **Ta pièce, à ta façon** : place chaque bande LED n'importe où dans la pièce (vue de dessus et 3D), plusieurs WLED, plusieurs bandes par câble DATA, RGBW, Art-Net et sACN pour le DMX (couleur, dimmer, strobe, pan/tilt, fumée).
- **La main quand tu veux** : forcer un moment, une scène, des couleurs ou une harmonie ; boutons flash, strobe, blackout, drop et mega drop ; 8 mémoires ; pads et potards MIDI (apprentissage), horloge MIDI, OSC, raccourcis globaux, la barre des menus de macOS.
- **Page de contrôle** : la fenêtre est une page web servie par l'app, ses onglets dans la barre de titre ; avec « ouvrir au réseau local », un téléphone ou une tablette sur le Wi-Fi peut piloter le show (avec une clé contenue dans le lien).
- **Sans danger pour les yeux** : 3 flashs par seconde au plus (WCAG 2.3.1, ITU-R BT.1702), sauf en profil « Festival » (6, avec avertissement) ; pas de flash rouge saturé ; repos forcé après trop de strobe.
- **5 langues** : français, anglais, espagnol, allemand, italien.

## Où elle tourne

| | App Mac | Serveur (Linux, Raspberry Pi, Windows avec WSL) |
|---|---|---|
| Show, scènes, pièce, WLED / Art-Net / sACN, page de contrôle | ✓ | ✓ (page dans un navigateur) |
| Son | tout le Mac ou une app, un fichier audio | ce que joue la machine, ou l'entrée d'une carte son |
| Réseau de tempo Beat This! et de style | ✓ | pas encore (Core ML ; une version ONNX vient ensuite) |
| Bibliothèque DJ, Ableton Link, OSC | ✓ | ✓ |
| MIDI, raccourcis globaux, morceau joué dans Spotify ou Musique, recherche des WLED, calibration de la latence | ✓ | — (ajoute les WLED par adresse IP) |

## App Mac

### Prérequis

- macOS 14.2 ou plus récent
- Xcode 26 ou plus récent pour compiler (l'icône est un fichier Icon Composer)
- Des contrôleurs WLED sur le même réseau, et/ou un nœud Art-Net / sACN pour le DMX

### Compiler et lancer

```bash
./build-app.sh && open build/Dropsight.app
```

- La première fois, macOS demande **l'enregistrement audio** (le son seulement, pas l'écran), le **réseau local** (pour trouver et piloter tes WLED), et en option le **micro** (seulement pour la calibration automatique de la latence).
- Le script signe l'app avec un certificat local stable gardé dans `.signing/` (ignoré par git) : macOS garde les autorisations d'une compilation à l'autre.
- Pour la distribuer : `SIGN_IDENTITY="Developer ID Application: …" NOTARY_PROFILE=… ./build-app.sh` signe avec un Developer ID et notarise.

Tests : `swift test` (et `docker build .` pour vérifier que le serveur Linux compile toujours). Analyse sur des morceaux annotés (Harmonix Set, GTZAN…) : `swift run -c release ShowEval <dossier>`, avec un fichier `<nom>.beats` à côté de chaque audio.

## Serveur (Linux, Raspberry Pi, Windows)

Le même show sans la fenêtre du Mac : le serveur écoute le son de la machine et se pilote depuis un navigateur (téléphone, tablette, ordinateur) sur le port 8765. Il prend environ 10 % d'un cœur et 30 Mo de mémoire : un Raspberry Pi 4 ou 5 à côté des LEDs suffit.

```bash
swift build -c release --product Dropsight --static-swift-stdlib
sudo install .build/release/Dropsight /usr/local/bin/dropsight
sudo mkdir -p /usr/local/share/dropsight && sudo cp -R Web /usr/local/share/dropsight/
dropsight --library ~/Musique
```

Ou avec Docker, le son arrivant par l'entrée d'une carte son :

```bash
docker build -t dropsight .
docker run --network host --device /dev/snd -v dropsight:/root/.config -e DROPSIGHT_CAPTURE="arecord -q -t raw -f FLOAT_LE -r 48000 -c 1" dropsight
```

- **Son** : par défaut ce que joue la machine (`parec`, PulseAudio ou PipeWire), sinon son entrée par défaut (`arecord`). `DROPSIGHT_CAPTURE` donne n'importe quelle commande qui écrit du float32 mono 48 kHz brut, par exemple une carte son USB branchée sur la sortie booth de la table de mixage : `DROPSIGHT_CAPTURE="arecord -q -D hw:1 -t raw -f FLOAT_LE -r 48000 -c 1" dropsight`.
- Au lancement, il affiche les adresses de la page, avec la clé dont les autres appareils ont besoin. Les réglages sont gardés dans `~/.config/dropsight.plist` ; `ffmpeg` lit les fichiers de la bibliothèque.

### Sous Windows (WSL)

Le serveur Linux tourne aussi sous Windows 11 dans WSL, piloté depuis le navigateur sur http://localhost:8765 :

1. Dans PowerShell : `wsl --install -d Ubuntu`. Pour que les téléphones et les diffusions Art-Net passent, mets `[wsl2]` et `networkingMode=mirrored` dans `%UserProfile%\.wslconfig`, puis `wsl --shutdown`.
2. Dans Ubuntu : installe Swift (swift.org/install/linux), `sudo apt install pulseaudio-utils ffmpeg`, puis compile et installe comme ci-dessus.
3. **Son** : dans WSL, Dropsight écoute le périphérique d'*enregistrement* par défaut de Windows. Pour éclairer ce que joue Windows, mets « Mixage stéréo » (Paramètres du son → Enregistrement, afficher les périphériques désactivés) ou un câble virtuel comme VB-Cable en enregistrement par défaut ; ou branche la table de mixage sur l'entrée ligne.
4. `dropsight --library /mnt/c/Users/<toi>/Music`

## Vie privée

Tout tourne sur ta machine. Rien n'est envoyé nulle part, sauf, si tu l'actives, le titre et l'artiste du morceau joué à Deezer pour trouver son genre. La page de contrôle ne répond qu'à cette machine, sauf si tu l'ouvres au réseau local.

## Organisation du code

| Dossier | Contenu |
|---|---|
| `Sources/ShowCore` | Analyse, moteur de lumière, sorties (DDP, Art-Net, sACN), serveur web. Sans interface ; c'est ce que couvrent les tests. |
| `Sources/Dropsight` | L'app macOS et le serveur Linux : capture audio, pipeline, contrôles (MIDI, OSC, raccourcis), menus, l'API de la page. |
| `Sources/ShowEval` | Outil en ligne de commande pour noter l'analyse sur de vrais morceaux. |
| `Web` | La page de contrôle (HTML, CSS et JS simples) et ses traductions. |
| `Models` | Modèles Core ML (Beat This!, Discogs-EffNet) et leurs licences. |
| `Vendor/AbletonLink` | SDK Ableton Link et Asio. |

## Contribuer

Voir [CONTRIBUTING.md](CONTRIBUTING.md).

## Licence

Dropsight est un logiciel libre sous **GNU General Public License v3.0 ou ultérieure** ([LICENSE](LICENSE)). C'est obligatoire : il inclut Ableton Link, sous GPL v2 ou ultérieure.

Les parties tierces gardent leur licence :

| Partie | Auteur | Licence |
|---|---|---|
| Modèle [Beat This!](https://github.com/CPJKU/beat_this) (`Models/BeatThis.mlmodelc`) | CPJKU, JKU Linz | MIT |
| Modèle [Discogs-EffNet](https://essentia.upf.edu/models.html) (`Models/EffNetDiscogs.mlmodelc`) | MTG, Universitat Pompeu Fabra | CC BY-NC-SA 4.0, **usage non commercial seulement** |
| [Ableton Link](https://github.com/Ableton/link) (`Vendor/AbletonLink`) | Ableton AG | GPL v2 ou ultérieure |
| [Asio](https://think-async.com/Asio/) (`Vendor/AbletonLink/asio`) | Christopher M. Kohlhoff | Boost Software License 1.0 |

À cause du modèle Discogs-EffNet, une version qui le contient ne peut pas être vendue ni utilisée commercialement. L'app marche sans : supprime `Models/EffNetDiscogs.mlmodelc` et le style est deviné à partir du tempo et des percussions.

WLED est une marque de ses auteurs ; Dropsight n'est affilié ni à WLED, ni à Ableton, ni à rekordbox, ni à Serato.
