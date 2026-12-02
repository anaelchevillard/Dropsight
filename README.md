# wLED Music Show

App macOS (14.2+) qui écoute la musique du Mac (tout le système, une app au choix, ou un fichier analysé à l'avance), l'analyse en temps réel et transforme la pièce en show de concert sur des contrôleurs [WLED](https://kno.wled.ge) et des projecteurs DMX.

## Lancer

```bash
./build-app.sh && open "build/wLED Music Show.app"
```

- **Autorisations** : seulement « Enregistrement audio » (plus d'enregistrement d'écran), « Réseau local », et le micro pour la calibration. Le script signe l'app avec un certificat local stable (`.signing/`, ignoré par git) : macOS garde les autorisations d'une compilation à l'autre.
- **Distribution** : `SIGN_IDENTITY="Developer ID Application: …" NOTARY_PROFILE=… ./build-app.sh` signe avec un Developer ID et notarise.
- **Tests** : `swift test`. Évaluation sur de vrais morceaux annotés (Harmonix Set, GTZAN…) : `swift run -c release ShowEval <dossier>`, avec un fichier `<nom>.beats` à côté de chaque audio (format `temps [position dans la mesure]`).

## Fonctionnalités

**Sources audio**
- Capture Core Audio (process taps) : tout le système ou une app. Les processus auxiliaires sont regroupés sous leur app (Chrome Helper → Chrome).
- **Fichier audio analysé à l'avance** : deux passes, drops calés sur le temps exact, compte à rebours exact avant chaque drop, palette tirée de la pochette, titre et artiste.

**Analyse** ([Analyzer.swift](Sources/ShowCore/Analyzer.swift))
- Séparation percussions/harmonie (HPSS) → kick, snare, hi-hat, accents, crash.
- Tempo : autocorrélation + recalage de phase par peigne (fonctionne sans kick) + correction d'octave par le snare.
- Le 1er temps de la mesure est déduit des changements d'accords, des crashs et du snare sur 2 et 4.
- Phrases de 16 temps, prédiction du drop, détection du « stop » avant le drop, drop détecté à la trame près : **le drop = le kick et la basse qui reviennent en plein après 4 mesures sans eux** (ce que le public entend comme le drop), même si la montée n'a pas été repérée.
- Sections : Intro / Couplet / Refrain (y compris par répétition harmonique) / Montée (risers, roulements de snare, basses coupées) / Drop / Break.
- Tonalité (FFT 8192, pics spectraux), ambiance (mode × brillance × intensité), style estimé, volume perçu en LUFS, voix (SoundAnalysis).
- Seuils de drop ajustés par tes retours (« DROP ! » / « Pas un drop »).
- **Sets DJ (festival, Boiler Room)** :
  - un drop n'est accepté qu'après au moins 8 temps de break ou de montée, quand le kick et la basse reviennent ensemble ;
  - une coupure d'une mesure dans le groove n'est pas un drop ;
  - **faux drop** : si le kick disparaît dans le temps qui suit, on revient en montée ;
  - montée détectée par les risers, le roulement de snare ou la basse coupée sous le kick ;
  - **changement de morceau** entendu par l'IA de style : toutes les 5 s, l'empreinte du son des 20 dernières secondes est comparée à celle du morceau jusque-là ; deux écarts de suite = nouveau morceau. Marche même quand la tonalité et le tempo ne bougent pas (mix DJ calés, fondus Spotify). Sur 3 mix de test (fondu 2 s, mix DJ 8 s, blanc d'1 s) : 15 changements sur 15, aucun faux, ~20-25 s après le changement ; l'ancienne détection (harmonie, timbre du kick, BPM, mesure par mesure) n'en trouvait aucun. Elle reste en plus.

**Effets** ([ShowEngine.swift](Sources/ShowCore/ShowEngine.swift))
- **Danser dans le noir** : réglage « Obscurité ».
  - Seule une partie des LEDs s'allume (segments, zone principale qui tourne à chaque mesure).
  - Un budget de lumière par section garde la pièce sombre.
  - La pleine puissance est réservée aux grands moments : impact du drop, coup toutes les 8 mesures, crash.
- **Une identité de couleur par morceau** :
  - 2 couleurs (dominante + accent) choisies selon l'ambiance, ou prises de la pochette ;
  - fondu de 6 s au changement de morceau ;
  - les couleurs s'inversent au drop.
- **Plafond comme un écran** : avec des bandes parallèles, l'app dessine sur tout le plafond (barre qui balaie, bande par bande, vagues diagonales, onde depuis le centre, faisceau qui tourne).
- **Logique d'ingé light, au rythme de l'énergie** : chaque moment du morceau a son *cue*, gardé tout le morceau (le 2e refrain ressemble au 1er). Ce qui change, c'est **à quelle vitesse** : passage calme = une seule scène tenue ; couplet = une variation lente toutes les 8 mesures ; refrain = blocs de 8 mesures, variation toutes les 4 ; pic (morceau rapide et fort) = blocs de 4 mesures A B A C et une variation à chaque mesure (fill sur la 4e). **Drop = à fond jusqu'au bout** : blocs de 2 mesures, une variation toutes les 2 temps, un flash sur chaque « 1 », un coup plein toutes les 4 mesures, une rafale de strobe toutes les 8, des impacts secs (éclairs de 0,12 s) et pas de baisse de puissance en cours de drop. Le contraste calme / rapide est voulu : c'est lui qui fait taper le drop.
- **Ambiance de soirée** (activée par défaut) : un thème de trois couleurs voisines mais bien distinctes (Rouge = rouge, orange, rouge-rose ; Bleu nuit = bleu, bleu ciel, indigo ; Violet UV, Magenta, Cyan glacé, Vert acide…) gardé sur plusieurs morceaux, avec des flashs blancs, comme un kit de club. Ni monochrome ni multicolore : chaque moment du morceau est mené par une autre des trois couleurs (couplet, refrain, drop), la couleur qui mène change toutes les 8 mesures dans un refrain ou un drop (16 dans un couplet), et chaque morceau commence par une autre couleur du thème. Il ne change qu'après 3 morceaux ou quand la musique change de style, et seulement à un moment clé : sur un drop (le nouveau thème tombe avec l'impact), ou une minute après le début d'un morceau sans drop. Désactivée : un trio de couleurs par morceau, comme avant.
- **Reconnaissance du morceau** (option, désactivée par défaut) : lit le titre joué dans Spotify ou Musique (en local ; macOS demande l'autorisation une fois). Changement de morceau exact, et même morceau = mêmes scènes à chaque soirée. Avec Musique, le genre du morceau est lu en local et cale le style ; sinon, option : chercher le genre sur Deezer (envoie titre et artiste). Shazam n'est pas utilisable sans compte développeur Apple payant ; les sons de YouTube ou d'un mix DJ ne sont pas reconnus.
- Les bandes se désynchronisent par bloc (ensemble, inversées, décalées, miroir), toujours ensemble pendant les 8 premières mesures d'un drop. En Trance / Hard, un bloc sur deux copie le kick, l'autre montre la scène seulement sur les kicks.
- **Sécurité photosensible** : 3 flashs/s au plus (WCAG 2.3.1, ITU-R BT.1702) dans tous les profils sauf « Festival » (6/s, avec avertissement) ; pas de flash rouge saturé en profils Doux et Sécurité.
- **Confort des yeux** : pas de flash à chaque temps, des lumières qui montent et descendent en douceur ; le vrai strobe blanc est réservé à la fin des montées et aux premiers temps du drop (fader Strobe, coupé en profils Doux / Sécurité photosensible).
- 16 duos de couleurs façon festival (couleur saturée + complémentaire : rose/cyan, jaune/magenta, vert/violet…), tirés pour chaque morceau ; deux morceaux de suite n'ont jamais la même couleur principale ; pas de blanc comme couleur, le rouge est gardé pour les drops intenses.
- **~45 scènes** réparties par section (calme : étoiles, plasma, aurore, flaque, dérive ; couplet : comète, serpent sur tout le câble, pluie, balle, damier, égaliseur basses/médiums/aigus ; refrain : convergence, ping-pong, spirale, volet de couleur, mesure comptée, trio ; montée : échelle, étau, fermeture ; drop : battement de cœur, blocs, serpent rapide, onde de choc, pluie rapide, trio tournant…). Une nouvelle scène toutes les 8 mesures, jamais deux fois la même d'affilée.
- **Méga drop** : après une longue montée qui va jusqu'au bout et sur un drop fort, 2 mesures de flashs pleins, chaque bande d'une couleur différente, tout l'arc-en-ciel y passe. Au plus une fois par morceau et une fois toutes les 10 minutes (profils Club et Festival seulement), pour que ça reste un moment unique.
- Les montées remplissent les bandes jusqu'au bout, de plus en plus vite (toutes les 4, puis 2, puis 1 mesure).
- **Jamais tout le plafond allumé longtemps** : si la plupart des LEDs restent allumées plus d'une seconde, même faiblement (traînées comprises), la lumière se regroupe en quelques taches qui bougent lentement et le reste s'éteint (sauf flashs et gros moments). Et jamais rien : si la scène reste presque noire alors que la musique joue, quelques segments pulsent sur le temps.
- **Drop** : que des frappes sur le temps sur toute la longueur des bandes, noir entre deux (claque sur le 1 et bande par bande, barre qui traverse, éclatement du milieu vers les bouts, fermeture éclair, roulement en triolets sur le 4e temps, poursuite à la croche, blocs, serpent, onde de choc, pluie). La limite de lumière porte sur la moyenne d'environ 1 s : une frappe courte peut aller à fond, une lumière qui dure est retenue.
- **Une couleur par morceau** : un trou de son (plus de 8 s de silence) ne change plus les couleurs ; seul un vrai nouveau morceau le fait (noté dans le journal : « Nouveau morceau détecté »).
- **Tempo par IA (Beat This!, CPJKU, licence MIT)** : un réseau de neurones converti en Core ML relit les 30 dernières secondes toutes les 2 s et recale le tempo, les temps et le « 1 » de la mesure (affiché « IA » comme source du tempo). En mode fichier, il analyse tout le morceau d'avance. Sur 6 morceaux réels, temps trouvés 74 % au lieu de 34 %, premiers temps 58 % au lieu de 20 % (`ShowEval --ia <dossier>`). L'IA ne recale que **les lumières** : l'analyse des montées et des drops garde sa propre horloge (recaler celle-ci dégradait la détection des drops, mesuré : F 0,73 → 0,56). Le tap tempo et l'horloge MIDI restent prioritaires. Le modèle est dans `Models/BeatThis.mlmodelc`.
- **Style par IA (Discogs-EffNet, MTG-UPF, licence CC BY-NC-SA 4.0, usage non commercial)** : un second réseau, converti en Core ML, écoute le son lui-même et reconnaît 400 styles Discogs (Hard Techno, Schranz, UK Garage, Donk, Deep House…). Il marche sur n'importe quelle source (YouTube, mix DJ). En direct, il réécoute les 5 dernières secondes toutes les 5 s et fait la moyenne depuis le début du morceau (style décidé après 10 s) ; en mode fichier, il écoute tout le morceau. Son style passe avant le genre lu dans le lecteur et avant l'estimation tempo/kick. Le journal affiche « Style entendu par l'IA : … ». Sur les 6 morceaux de test, les styles trouvés correspondent à ceux de la version Python d'origine. Le modèle est dans `Models/EffNetDiscogs.mlmodelc`.
- **Bandes désynchronisées** : selon la phrase, les 3 bandes jouent ensemble, en sens inverse, décalées, ou la bande du milieu en miroir une demi-mesure plus tard.
- **36 trios de couleurs** (principale, accent, 3e couleur) rangés en familles ; le ressenti du morceau choisit la famille : techno → acide / glace / profond, chill ou lent → coucher de soleil / profond / bonbon, euphorique → néon / bonbon.
- **Transitions** : entre deux scènes, fondu, volet le long des bandes, bande après bande ou depuis le milieu ; à un changement de morceau, les nouvelles couleurs coulent le long des bandes. Chaque drop entre différemment (flash, onde de choc, bandes qui claquent l'une après l'autre, trio).
- **Tempo** : au-delà de 150 BPM (drum & bass), les formes bougent à mi-tempo pour rester lisibles.
- **Mode kick (techno, Justice, Gesaffelstein, et tout le style Trance / Hard dès que le kick joue)** : quand le kick tourne sans arrêt, la lumière arrête de « raconter une structure » et copie la musique : les animations qui bougent ne s'allument que sur les kicks (noir entre deux), et un créneau sur trois copie le kick tel quel (chaque kick allume la bande suivante ou frappe tout le plafond), les snares et les stabs de synthé posent la couleur d'accent, le retour du kick après une coupure fait un impact de couleur + une rafale de strobe, et la dernière mesure de chaque bloc de 4 a son strobe.
- Strobe = éclairs d'une seule image : ça éblouit et fige le mouvement comme un vrai strobe, sans éclairer la pièce (on reste dans le noir).
- Strobe blanc froid en fin de montée ; au drop, strobe en couleur (principale → accent → 3e couleur → blanc froid), environ 5 s après une vraie montée, 4 temps sinon. Les flashs de couleur durent 2 images pour qu'on voie la couleur. Sur les bandes RGBW, la LED blanche (souvent chaude) ne sert qu'aux teintes chaudes.
- Changement de morceau : il faut une autre tonalité que tout le morceau entendu jusque-là, confirmée par le son ou le tempo pendant 6 mesures (seuils mesurés sur de vrais morceaux et mix). `swift run -c release ShowEval --trace <fichiers audio>` montre ce que voit l'analyse.
- Tempo : impulsion locale prédominante (PLP) pour garder la phase sans kick ; dans un mix à deux tempos, le nouveau doit dominer 4 mesures avant d'être adopté.
- **Bandes sur un même câble DATA** (Appareils › zone WLED › « Bandes sur ce câble DATA ») : choisis le nombre de bandes ; la bande sélectionnée s'allume en rouge sur les vraies LEDs pour ajuster sa longueur. Ordre et sens sont déduits du câble (montage en S), les effets traversent toutes les bandes dans le même sens.
- Zones placées dans la pièce : les ondes de choc partent du centre de la salle.
- Rôles par zone : Tout, Ambiance, Accents, Strobe/FX, Spectre (y compris matrices 2D).
- Fondus d'un temps entre scènes (coupure franche au drop).
- Effets :
  - « pompe » façon sidechain sur le kick ;
  - blackout avant le drop ;
  - décompte de la montée, mesure par mesure ;
  - comètes ;
  - aurore ;
  - éclairs à contretemps.
- Instruments : basses → centre, snare → bords, hi-hats → étincelles, voix → teinte selon la note, crash → flash.
- Directeur de show :
  - profils Doux, Club, Festival, Sécurité photosensible ;
  - fréquence de flash plafonnée ;
  - repos forcé après trop de strobe.
- Couleurs interpolées en OKLCH, gamma, tramage temporel, RGBW.

**Sorties**
- WLED en DDP, avec plusieurs appareils, plusieurs zones par appareil et le RGBW.
- Art-Net et sACN pour le DMX : couleurs, dimmer, strobe, pan/tilt des lyres, fumée sur les drops.
- « Audio sync » WLED (UDP 11988) pour que les effets son-réactifs intégrés à WLED suivent l'analyse du Mac.

**Interface**
- **Page de contrôle web** (dossier `Web/`, servie par l'app sur le port 8765) : l'app fait tous les calculs, la page affiche l'état et envoie les commandes. La fenêtre « Live » de l'app montre cette page. Minimaliste : aperçu du plafond, moment, tempo, 3 réglages, 4 effets (Flash, Strobe et Blackout maintenus, Drop) ; « Prendre la main » déplie le moment, l'effet, les couleurs, la vitesse (moitié / double), les 8 mémoires et « Tout remettre en auto ». Les choix à la main tombent au début de la mesure suivante (réglable). Clavier : Espace tap, Entrée drop, 1-0 effets, ← → effet, ↑ ↓ vitesse, E flash, S / B maintenus, F figer, C autres couleurs, A auto. Par défaut la page n'est accessible que depuis le Mac ; Réglages › Contrôles › « Piloter depuis un téléphone » l'ouvre au Wi-Fi (sans mot de passe : n'importe quel appareil du réseau peut alors piloter).
- Découverte automatique des WLED (mDNS).
- Configurations enregistrées (Salon, Soirée…).
- Salle 3D, timeline d'analyse, barre des menus.
- Pupitre : tap tempo, drop, blackout, strobe, figer, autres couleurs / garder ces couleurs (les palettes refusées ne reviennent plus). Raccourcis globaux ⌃⌥ + lettre.
- **Pupitre manuel** : forcer le moment (Intro, Couplet, Refrain, Montée, Drop, Break, ou Auto), choisir l'effet parmi ceux du moment, choisir un des 36 trios de couleurs, strobe en couleur (le bouton Strobe flashe les couleurs du morceau au lieu du blanc).
- Faders Intensité / Obscurité / Strobe, pilotables par les potards MIDI (apprentissage). Ambiances en un clic : Apéro, Soirée, After, Festival.
- Vue du plafond (de dessus, floutée en mode diffuseur), **set de démo** intégré pour essayer sans musique.
- Réseau surveillé toutes les 5 s (latence, Wi-Fi, limite de courant ABL du WLED) ; 30 images/s si le Wi-Fi est lent ; à l'arrêt, les LEDs sont rendues à WLED tout de suite (ou éteintes).
- Sessions live : audio (.caf, lisible même si l'app est quittée en cours) + tes « DROP ! » / « Pas un drop » (.labels) pour mesurer la détection avec `ShowEval`. Journal : `~/Library/Logs/wLED Music Show.log`.
- MIDI : pads avec apprentissage, horloge MIDI pour se caler sur un logiciel DJ.
- **Ableton Link** (SDK d'Ableton, licence GPL v2+, dans `Vendor/AbletonLink`) : quand rekordbox (bouton LINK en mode Performance), Serato ou Ableton est sur la même session, les lumières suivent leur tempo, leurs temps et le « 1 » de la mesure (source du tempo affichée « Link »). L'app écoute seulement, elle ne change jamais le tempo. L'IA de tempo se met en pause ; le tap tempo et l'horloge MIDI restent prioritaires. Réglage dans Réglages › Synchro. Si tu distribues l'app, la GPL impose de fournir le code source.
- OSC (port 9000).
- Calibration automatique de la latence au micro (gère les enceintes Bluetooth).
- Palette personnalisée, lancement à l'ouverture de session, accueil guidé, enregistrement des sessions.

## Non inclus (et pourquoi)

| Idée | Raison |
|---|---|
| ShazamKit (titre du morceau en cours) | Nécessite un compte Apple Developer et l'activation du service sur l'App ID. |
| « Now Playing » des autres apps | API privée bloquée depuis macOS 15.4. |
| Modèles madmom / Essentia / allin1 | Licences non commerciales ou AGPL, et Python. Remplacés par l'analyse en deux passes du mode fichier. |
| Sparkle (mises à jour auto) | Demande un serveur pour publier les mises à jour et des clés de signature. |
| Philips Hue / Nanoleaf, texte sur matrice | Hors du cœur WLED/DMX, à ajouter si besoin. |
