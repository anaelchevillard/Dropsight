<div align="center">

<img src="Resources/banner.png" alt="Dropsight : la meilleure app WLED pour éclairer ta soirée" width="100%">

**Transforme n'importe quelle musique en show lumière de club sur tes LEDs WLED et tes projecteurs DMX, en direct, drops compris.**

[![Licence : GPL v3](https://img.shields.io/badge/licence-GPL%20v3-blue.svg)](LICENSE)
![macOS 14.2+](https://img.shields.io/badge/macOS-14.2%2B-black?logo=apple)
![Linux · Raspberry Pi · Windows (WSL)](https://img.shields.io/badge/serveur-Linux%20%C2%B7%20Raspberry%20Pi%20%C2%B7%20Windows-orange?logo=linux&logoColor=white)

*[English version](README.md)*

</div>

Dropsight écoute ce qui passe (Spotify, rekordbox, Serato, un set sur CDJ), comprend la musique et éclaire la pièce comme le ferait un ingé lumière : calme sur les couplets, ça monte avec la montée, tout donner sur le drop. Pas de timecode, rien à préparer, pas besoin de micro.

## Fonctionnalités

- 🎧 **N'importe quelle source, en direct** : tout le Mac, une app, ou l'entrée d'une carte son. Rien à préparer.
- 🧠 **Comprend la musique** : tempo, mesures, intro / refrain / montée / drop / break, faux drops, changements de morceau dans un mix, style.
- 💡 **Éclaire comme un pro** : environ 45 scènes, harmonies de couleurs, strobe sur les drops, le noir gardé pour le contraste.
- 🏠 **Ta pièce** : place chaque bande LED dans une vue 3D ; WLED (DDP), Art-Net et sACN pour les projecteurs DMX (PAR, lyres, fumée).
- 🎛️ **La main quand tu veux** : boutons flash, strobe, blackout, drop, contrôleurs MIDI, OSC, Ableton Link.
- 📱 **Pilote depuis ton téléphone** : la page de contrôle s'ouvre dans n'importe quel navigateur sur ton Wi-Fi.
- 👀 **Sans danger pour les yeux** : flashs gardés sous la limite épilepsie (3 par seconde), pas de flash rouge saturé.

## Comparaison

| | **Dropsight** | [LedFx](https://www.ledfx.app) | [WLED Audio Reactive](https://kno.wled.ge/advanced/audio-reactive/) | [SoundSwitch](https://www.soundswitch.com) | [rekordbox Lighting](https://rekordbox.com/en/feature/lighting/) |
|---|:-:|:-:|:-:|:-:|:-:|
| Gratuit et open source | ✅ | ✅ | ✅ | ❌ | ❌ |
| Marche avec n'importe quel lecteur ou logiciel DJ | ✅ | ✅ | ✅ | ❌ | ❌ |
| Suit le tempo et les temps | ✅ | 🟡 | 🟡 | ✅ | ✅ |
| Détecte les montées et les drops en direct | ✅ | ❌ | ❌ | ❌ | ❌ |
| Connaît la structure du morceau (intro, refrain, break) | ✅ | ❌ | ❌ | ✅ | ✅ |
| Aucune préparation des morceaux | ✅ | ✅ | ✅ | ❌ | ❌ |
| Bandes LED WLED | ✅ | ✅ | ✅ | ❌ | ❌ |
| Projecteurs DMX (Art-Net, sACN) | ✅ | 🟡 | ❌ | ✅ | ✅ |
| Ableton Link | ✅ | ❌ | ❌ | ✅ | ✅ |
| Pilotage depuis le navigateur d'un téléphone | ✅ | ✅ | ✅ | ❌ | ❌ |
| Limite de flashs intégrée contre l'épilepsie | ✅ | ❌ | ❌ | ❌ | ❌ |

✅ oui · 🟡 en partie · ❌ non. D'après la documentation publique de chaque produit, décembre 2026.

## Installation

### App Mac

**[⬇ Télécharger la dernière version](https://github.com/anaelchevillard/Dropsight/releases/latest)** (macOS 14.2+, Apple Silicon). Dézippe, glisse Dropsight dans Applications. La première fois, macOS ne peut pas la vérifier : ouvre **Réglages Système → Confidentialité et sécurité** et clique **Ouvrir quand même**.

Ou compile-la toi-même, avec [Xcode 26](https://apps.apple.com/app/xcode/id497799835) :

```bash
git clone https://github.com/anaelchevillard/Dropsight.git
cd Dropsight
./build-app.sh && open build/Dropsight.app
```

La première fois, autorise **l'enregistrement audio** (le son seulement, pas l'écran) et le **réseau local** (pour joindre tes lumières).

### Serveur : Linux, Raspberry Pi, Windows

Le même show, piloté depuis un navigateur. Un Raspberry Pi 4 à côté des LEDs suffit.

```bash
docker build -t dropsight https://github.com/anaelchevillard/Dropsight.git
docker run --network host --device /dev/snd -v dropsight:/root/.config \
  -e DROPSIGHT_CAPTURE="arecord -q -t raw -f FLOAT_LE -r 48000 -c 1" dropsight
```

Compiler sans Docker, réglages du son, Windows avec WSL : voir le **[guide du serveur](docs/server.fr.md)**.

## Premiers pas

1. Ouvre l'onglet **Appareils** : tes WLED sont trouvés sur le réseau (ou ajoute-les par adresse IP).
2. Dans l'onglet **Salle**, place tes bandes.
3. Lance la musique et appuie sur **Lancer**.

## Contribuer

Rapports de bug, scènes lumière et traductions sont les bienvenus : voir [CONTRIBUTING.md](CONTRIBUTING.md).

## Licence

[GPL v3 ou ultérieure](LICENSE). Elle inclut [Ableton Link](https://github.com/Ableton/link) (GPL v2+), le modèle [Beat This!](https://github.com/CPJKU/beat_this) (MIT) et le modèle [Discogs-EffNet](https://essentia.upf.edu/models.html) (CC BY-NC-SA 4.0 : **pas d'usage commercial** d'une version qui le contient ; supprime `Models/EffNetDiscogs.mlmodelc` pour lever cette limite).

Tout tourne sur ta machine ; rien n'est envoyé nulle part, sauf le titre du morceau à Deezer pour trouver son genre, si tu l'actives.

WLED est une marque de ses auteurs. Dropsight n'est affilié ni à WLED, ni à Ableton, ni à AlphaTheta (rekordbox), ni à Serato, ni à inMusic (SoundSwitch).

> Fait avec [Claude Code](https://claude.com/claude-code), guidé et testé sur de vraies LEDs par son auteur.
