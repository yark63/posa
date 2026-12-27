<p align="center">
  <img src="docs/accueil.png" alt="Posa : pose tes fichiers ici, reprends-les plus loin." width="100%">
</p>

<p align="center">
  <b>Une petite étagère flottante pour ton Mac.</b><br>
  Tu y poses des fichiers le temps de changer de fenêtre, puis tu les emportes tous d'un coup.
</p>

<p align="center">
  <a href="https://github.com/yark63/posa/releases/latest"><b>Télécharger Posa</b></a>
  &nbsp;·&nbsp; gratuit &nbsp;·&nbsp; macOS 14 ou plus récent &nbsp;·&nbsp; puce Apple
</p>

## Comment ça marche

<img src="docs/geste.webp" alt="On attrape une photo, on secoue la souris, une poche arrive. On y pose trois photos, puis on les glisse ensemble dans un message." width="100%">

La secousse s'allume dans le guide, au premier lancement. Tu peux aussi faire <kbd>⌥</kbd> <kbd>Espace</kbd>, ou glisser un fichier sur l'icône en haut de l'écran.

Tes fichiers d'origine ne bougent pas : Posa en dépose une copie, sauf si tu choisis de les déplacer.

## Tes étagères restent à portée

<img src="docs/menu.png" alt="Le menu de Posa, en clair et en sombre : les dernières étagères y sont rangées en petites poches." width="100%">

Tu en as fermé une trop vite ? Elle t'attend dans le menu, en haut de l'écran.

## Tout se fait sur place

<img src="docs/actions.png" alt="Le menu d'une étagère : AirDrop, Copier et Aperçu en grand, puis les actions sur les images, la couleur et les options." width="100%">

Clique sur les trois points de l'étagère : envoyer, convertir, renommer, ranger. Pas besoin d'ouvrir une autre app.

## Et aussi

| | |
|---|---|
| **Images** | convertir, réduire, assembler, retirer les données cachées |
| **Documents** | créer un PDF ou un ZIP, copier le texte d'une image |
| **Envoyer** | AirDrop, Mail, Messages, ou n'importe quelle app |
| **Ranger** | coller l'étagère au bord de l'écran, surveiller un dossier |

## Installer

1. [Télécharge Posa](https://github.com/yark63/posa/releases/latest), ouvre le ZIP et glisse l'app dans **Applications**.
2. Ouvre-la. macOS la bloque la première fois, car elle ne passe pas par le programme payant d'Apple.
3. Va dans **Réglages Système > Confidentialité et sécurité**, puis clique sur **Ouvrir quand même**.

Ensuite, Posa te propose ses mises à jour toute seule. Rien ne s'installe sans ton clic.

## Tes fichiers restent chez toi

Pas de compte, pas de pub, pas de statistiques. Posa va sur Internet pour une seule chose : regarder ici, une fois par jour, s'il existe une nouvelle version. Tu peux l'éteindre dans les réglages.

<details>
<summary><b>Construire Posa soi-même</b></summary>

<br>

Il faut Xcode. Posa est écrite en Swift et AppKit.

```bash
git clone https://github.com/yark63/posa.git && cd posa
./scripts/create-signing-key.sh   # facultatif : macOS retient alors tes autorisations
./scripts/bundle.sh release       # crée build/Posa.app
swift test
```

</details>

## Un souci, une idée ?

[Écris-le ici](https://github.com/yark63/posa/issues), en français or in English. The app itself is in French for now.

<sub>Posa est libre, sous [licence GPL v3](LICENSE). Les mises à jour utilisent [Sparkle](https://sparkle-project.org).</sub>
