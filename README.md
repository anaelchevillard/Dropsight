# wLED Music Show

App macOS qui écoute l'audio du Mac (tout le système ou une seule app : Spotify, Music, navigateur…), analyse la musique en temps réel et pilote un contrôleur [WLED](https://kno.wled.ge) comme un vrai show de concert.

## Lancer

```bash
./build-app.sh && open "build/wLED Music Show.app"
```

Ou, pour développer : `swift run WLEDShow`, et `swift test` pour les tests.

Au premier lancement, autorise **Enregistrement de l'écran et audio système** (Réglages Système › Confidentialité). ScreenCaptureKit en a besoin pour capturer l'audio. Ensuite, autorise **Réseau local**. Les deux nécessitent macOS 14 ou plus.

1. Choisis la source audio : tout le système ou une app.
2. Entre l'IP du WLED, puis **Connecter**. Le nombre de LEDs est lu via `/json/info`.
3. **Lancer le show**. Les couleurs partent en DDP (UDP 4048), et WLED passe tout seul en mode temps réel.

Sans WLED, l'aperçu des LEDs s'affiche quand même dans l'app.

## Analyse (`Sources/ShowCore/Analyzer.swift`)

| Quoi | Comment |
|---|---|
| Kick / hi-hat | Flux spectral (FFT 2048, Accelerate) sur les basses / aigus, seuil adaptatif |
| BPM | Autocorrélation de l'enveloppe d'onsets, pondérée autour de 120 BPM, puis lissée |
| Beat sync | Grille de beats verrouillée en phase sur les kicks ; « 1 » de la mesure = temps le plus appuyé |
| Sections | Énergie et basses par beat comparées à la moyenne du morceau : Intro, Couplet, Refrain, Montée (énergie ou aigus qui montent), **Drop** (saut brutal énergie + basses), Break, Silence |
| Tonalité / ambiance | Chroma + profils de Krumhansl (majeur/mineur) × intensité (tempo, densité rythmique) : Euphorique, Sombre/Intense, Chill, Mélancolique → palette de couleurs |
| Style | Heuristique (BPM, kick « four-on-the-floor », densité des hi-hats) : House/Techno, Trance, DnB, Hip-Hop… C'est une estimation, pas un classifieur entraîné. |

## Visuels (`Sources/ShowCore/ShowEngine.swift`)

- **Break / Intro** : dégradés lents qui respirent sur la mesure, lueur au centre portée par les médiums.
- **Couplet** : vagues de couleur qui défilent à la mesure, pulse sur le kick, étincelles sur les hi-hats.
- **Refrain** : blocs de couleur qui tournent à chaque beat, onde de choc depuis le centre sur chaque kick.
- **Montée** : les LEDs se remplissent des bords vers le centre, le strobe accélère (noires → croches → doubles) et les couleurs blanchissent.
- **DROP** : flash blanc plein écran, puis couleur par temps, ondes de choc et éclairs stroboscopiques à contretemps.
- La palette change toutes les 8 mesures.

Réglages : luminosité, stroboscope (désactivable pour les personnes photosensibles), **avance** en ms pour compenser la latence audio et réseau. Augmente-la si les lumières arrivent après le son.
