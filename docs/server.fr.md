# Serveur Dropsight (Linux, Raspberry Pi, Windows)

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

## Sous Windows (WSL)

Le serveur Linux tourne aussi sous Windows 11 dans WSL, piloté depuis le navigateur sur http://localhost:8765 :

1. Dans PowerShell : `wsl --install -d Ubuntu`. Pour que les téléphones et les diffusions Art-Net passent, mets `[wsl2]` et `networkingMode=mirrored` dans `%UserProfile%\.wslconfig`, puis `wsl --shutdown`.
2. Dans Ubuntu : installe Swift (swift.org/install/linux), `sudo apt install pulseaudio-utils ffmpeg`, puis compile et installe comme ci-dessus.
3. **Son** : dans WSL, Dropsight écoute le périphérique d'*enregistrement* par défaut de Windows. Pour éclairer ce que joue Windows, mets « Mixage stéréo » (Paramètres du son → Enregistrement, afficher les périphériques désactivés) ou un câble virtuel comme VB-Cable en enregistrement par défaut ; ou branche la table de mixage sur l'entrée ligne.
4. `dropsight --library /mnt/c/Users/<toi>/Music`

## Ce que le serveur ne fait pas encore

Le tempo et le style par réseau de neurones (Core ML ; une version ONNX vient ensuite), la recherche automatique des WLED (ajoute-les par leur adresse IP), le MIDI, les raccourcis globaux, le morceau joué dans Spotify ou Musique, la lecture d'un fichier audio, la calibration de la latence.
