# Aide, DNS Pair Watch

@ Pour commencer

## Ce qu'est DNS Pair Watch {#what}

DNS Pair Watch est un dashboard pour celles et ceux qui font tourner Pi-hole sur plus d'une machine, pour que le DNS continue de fonctionner quand l'une d'elles tombe en panne. La plupart utilisent une paire à la maison, un Pi principal et un Pi de secours. Certains en ont trois ou plus, ou des Pi en plusieurs lieux, par exemple à la maison et au bureau. DNS Pair Watch tourne sur chacun d'eux et les montre côte à côte. Vous voyez d'un coup d'œil si chacun répond, s'ils bloquent tous la même chose, à quelle température ils tournent et s'ils attendent des mises à jour.

Il fait aussi le travail courant, un Pi à la fois et seulement pendant qu'un autre Pi répond au DNS : mettre à jour les blocklists, mettre à niveau Pi-hole, installer les mises à jour système, redémarrer, faire des backups et les copier ailleurs. Et il apporte la preuve que votre DNS est résilient : un exercice de failover qui mesure la reprise, un rapport mensuel de disponibilité et un audit trail qui montre qui a fait quoi.

C'est un projet indépendant. Il n'est ni créé, ni approuvé, ni soutenu par Pi-hole LLC, et il fonctionne à côté de Pi-hole sans rien changer à Pi-hole.

### Comment il fonctionne

Chaque Pi a sa propre copie, et chaque copie ne mesure qu'elle-même. La page que vous ouvrez demande ses mesures à chaque Pi et les réunit. C'est pourquoi vous pouvez ouvrir le dashboard depuis n'importe quel Pi, ou par l'adresse partagée, et les voir tous.

| Partie | Ce qu'elle fait |
|---|---|
| Mesures | Toutes les 2 minutes, la température, une query de test, le bridage, les mises à jour en attente, le ventilateur, l'alimentation et si le Pi détient l'adresse partagée. |
| Détails | Toutes les 5 minutes, le matériel, les versions, les serveurs DNS, les blocklists, l'état du stockage, keepalived et nebula-sync, et des tests de trois services DNS publics (Quad9, Google et Cloudflare). |
| Serveur web | Sert la page et l'historique sur le port 8099, en IPv4 et IPv6. Il tourne sous l'utilisateur sans droits `nobody`. |
| Exécuteurs de tâches | De petits services système qui exécutent les tâches lancées depuis la page, après que le serveur web a vérifié que vous en avez le droit. |
| Backup de nuit | Un backup Teleporter de la configuration de Pi-hole à 03:30, gardé sur le Pi et copié vers les destinations choisies. |

Le serveur web n'exécute jamais rien lui-même en administrateur. Il dépose une demande dans un dossier, et un service système prévu pour cela seul la prend en charge. La partie tournée vers le réseau reste ainsi aussi petite et aussi démunie que possible.

## Ce qu'il vous faut {#need}

- Deux machines ou plus avec Pi-hole version 6, jusqu'à huit. Une seule machine fonctionne aussi, mais rien ne peut alors la remplacer.
- Raspberry Pi OS, Debian ou Ubuntu dans une version encore mise à jour, avec systemd et Python 3.9 ou plus récent. Pi-hole tourne aussi sur des systèmes comme Fedora ou Alpine, que DNS Pair Watch ne prend pas en charge.
- Pi-hole installé directement ou dans un conteneur Docker. L'installateur trouve le conteneur, ou vous le nommez avec `DPW_PIHOLE_CONTAINER`.
- Une adresse fixe pour chaque Pi, IPv4 ou IPv6.
- Des extras facultatifs que le dashboard affiche quand il les trouve : une adresse partagée avec keepalived, nebula-sync pour copier les réglages entre les Pi, dnscrypt-proxy pour un DNS chiffré, un SSD NVMe et un ventilateur. Une ligne pour un élément que vous n'avez pas affiche un tiret.

### Matériel

| Élément | Minimum | Recommandé |
|---|---|---|
| Carte | Raspberry Pi 3 B ou Zero 2 W, ou toute machine 64 bits sous Debian ou Ubuntu | Raspberry Pi 4 avec 2 Go ou plus, ou Raspberry Pi 5 |
| Mémoire | 1 Go | 2 Go, et 4 Go pour un réseau de bureau ou une vue centrale de nombreuses installations |
| Stockage | une carte SD de 8 Go avec 4 Go libres | un SSD NVMe ou USB, ou une carte SD A2 haute endurance de 32 Go |
| Réseau | Wi-Fi | Ethernet filaire |
| Alimentation | l'alimentation officielle | l'alimentation officielle, chaque Pi sur sa propre prise, et un petit onduleur pour le routeur et un Pi |

DNS Pair Watch est léger : son service web utilise environ 30 Mo de mémoire, une mesure prend quelques secondes de processeur toutes les deux minutes, et l'historique, les backups et l'audit trail restent bien en dessous de 300 Mo sur un an. Pi-hole demande à lui seul 512 Mo de mémoire et 2 Go d'espace libre. La partie la plus lourde est la recherche de trafic suspect, qui lit une journée de queries toutes les dix minutes. Avec 200 000 queries par jour, elle a pris environ 4 secondes sur une petite machine x86 : comptez plusieurs fois plus sur un Pi 3 et préférez un Pi 4 ou un Pi 5 pour un réseau chargé.

Certaines mesures n'existent que sur certains matériels. Un Pi 5 mesure sa tension d'entrée et sa consommation, un Pi 4 ne le peut pas. Les cartes SD n'ont pas de capteur de température.

## Installer {#install}

Copiez `install.sh` sur chaque Pi et lancez-le là. Il demande les adresses des deux premiers Pi et l'adresse partagée. Donnez les mêmes réponses et le même mot de passe admin sur chaque Pi.

```
sudo DPW_PASSWORD='a-strong-password' bash install.sh
```

Vous pouvez tout indiquer d'avance, ce qui convient à un script ou à un deuxième passage :

```
sudo DPW_PASSWORD='a-strong-password' \
     DPW_PI1_NAME='pi-hole' DPW_PI1_ROLE='Master' DPW_PI1_IP='192.168.1.10' \
     DPW_PI2_NAME='pi-backup' DPW_PI2_ROLE='Backup' DPW_PI2_IP='192.168.1.11' \
     DPW_SHARED_IP='192.168.1.12' bash install.sh
```

| Option | Signification |
|---|---|
| `DPW_ADMIN` | Le nom du premier admin, admin si vous n'en choisissez pas d'autre. |
| `DPW_PASSWORD` | Le mot de passe de cet admin, au moins 8 caractères. Sans elle, la première installation le demande. |
| `DPW_PI1_*`, `DPW_PI2_*` | Nom, rôle et adresse du premier et du deuxième Pi. Ajoutez d'autres Pi plus tard dans Paramètres. |
| `DPW_SHARED_IP` | L'adresse partagée du premier site, ou omettez-la si vous n'en utilisez pas. |
| `DPW_PORT` | Le port, 8099 si vous n'en choisissez pas d'autre. |
| `DPW_HTTPS=1` | Démarre avec HTTPS activé. |
| `DPW_CERT`, `DPW_KEY` | Votre propre certificat et sa clé, à la place de ceux que le Pi crée. |
| `DPW_FAILOVER=1` | Met aussi en place le failover avec keepalived, voir [Failover avec keepalived](#failover). |
| `DPW_FAILOVER_REPLACE=1` | Remplace une configuration keepalived que vous avez faite vous-même. Une copie en est gardée. |
| `DPW_LOG2RAM=1` | Garde les journaux système en mémoire pour ménager une carte SD. Un redémarrage est nécessaire ensuite. |
| `DPW_PIHOLE_CONTAINER` | Le conteneur Docker où tourne Pi-hole, quand l'installateur ne doit pas le chercher. |
| `DPW_PIN` | Le code PIN commun de la version 22 et antérieures, toujours accepté comme mot de passe admin. |

À la fin, l'installateur affiche l'adresse du dashboard, par exemple `http://192.168.1.10:8099`. Le relancer garde vos paramètres, utilisateurs, audit trail, historique et backups.

### Plus de deux Pi, et plus d'un lieu

Installez DNS Pair Watch sur chaque Pi avec le même mot de passe admin. Ouvrez ensuite **Paramètres**, appuyez sur **Ajouter un Pi** pour chaque Pi supplémentaire, indiquez son adresse et son site, et enregistrez sur chaque Pi. Déconnectez-vous puis reconnectez-vous pour être connecté aussi sur les nouveaux Pi, et enregistrez encore une fois pour qu'ils reçoivent les mêmes paramètres.

Un site est un lieu dont les Pi servent les mêmes appareils, en général une maison ou un bureau. Les Pi d'un même site se remplacent : une tâche qui interrompt le DNS sur l'un d'eux ne démarre que pendant qu'un autre Pi de ce site répond. Chaque site peut avoir sa propre adresse partagée.

### Installer depuis le dépôt apt

DNS Pair Watch existe aussi en paquet Debian dans un dépôt apt signé. Les mises à jour arrivent alors avec vos mises à jour système habituelles, et apt vérifie la signature de chaque paquet.

```
curl -fsSL https://raw.githubusercontent.com/JZep2025/DNS-Pair-Watch/apt/dnspairwatch-archive-keyring.gpg | sudo tee /usr/share/keyrings/dnspairwatch.gpg > /dev/null
echo "deb [signed-by=/usr/share/keyrings/dnspairwatch.gpg] https://raw.githubusercontent.com/JZep2025/DNS-Pair-Watch/apt ./" | sudo tee /etc/apt/sources.list.d/dnspairwatch.list
sudo apt update && sudo apt install dnspairwatch
sudo dnspairwatch-setup
```

`dnspairwatch-setup` pose les mêmes questions que `install.sh` et accepte les mêmes options. Un Pi qui fait déjà tourner DNS Pair Watch est mis à jour sur place à l'arrivée du paquet. Le dépôt contient exactement l'installateur signé par la clé de version, les deux voies installent donc la même chose. `sudo apt remove dnspairwatch` le retire et garde votre historique, `sudo apt purge dnspairwatch` efface aussi celui-ci.

## Premiers pas après l'installation {#first}

1. Ouvrez le dashboard et appuyez sur **Se connecter** dans le menu de gauche. Après une mise à jour depuis la version 22 ou antérieure, connectez-vous en tant qu'admin avec votre ancien PIN et choisissez un mot de passe.
2. Ouvrez **Paramètres**, vérifiez les noms, rôles, adresses et sites, et enregistrez sur chaque Pi.
3. Sous **Mon compte**, activez la connexion à deux facteurs.
4. Si vous utilisez HTTPS, faites confiance une fois à l'autorité de certification de chaque Pi sur chaque appareil, voir [HTTPS](#https).
5. Sous **Alertes**, configurez au moins un canal et envoyez un test.
6. Sous **Backups**, ajoutez une destination qui n'est pas le disque du Pi.
7. Sur chaque Pi, lancez l'autodiagnostic : `sudo dnspairwatch-doctor`. Il devrait finir sans rien de cassé.

@ Au quotidien

## Lire le dashboard {#read}

### Le menu à gauche

En haut : le nom, la version et sa date, puis chaque Pi avec sa durée de fonctionnement, si les listes sont identiques et quand nebula-sync a tourné pour la dernière fois. En dessous, les fonctions, la langue et le thème de couleur. Sur un téléphone, le menu se replie dans le bouton **Menu**.

### Le panneau du haut

**Sert le réseau** indique, pour chaque site, quel Pi détient l'adresse partagée. Il avertit quand plusieurs Pi la revendiquent ou quand aucun ne la détient. **Paramètres sur chaque Pi** compare les blocklists, règles d'autorisation et de refus, groupes, enregistrements DNS locaux et serveurs DNS de tous les Pi. Quand ils diffèrent, **voir quoi** liste chaque entrée que seuls certains Pi ont. **Outil de synchronisation** indique quand nebula-sync a copié les paramètres pour la dernière fois.

### Les cartes

Chaque Pi a une carte, et toutes les cartes montrent les mêmes lignes dans le même ordre, pour lire d'une carte à l'autre. Avec plus d'un site, les cartes sont groupées sous le nom de leur site. Le point près du nom est vert quand le DNS répond, rouge quand il ne répond pas et gris quand le Pi est injoignable ou n'a rien envoyé depuis 5 minutes.

| Section | Ce que vous voyez |
|---|---|
| État | Si le DNS répond, et la part des vérifications réussies sur la période § Le dernier exercice de failover et l'état de keepalived § Temps de résolution, durée de fonctionnement et dernière mesure |
| Mises à jour | Versions de Pi-hole et mises à niveau en attente § nebula-sync, paquets système et conteneurs Docker § La fenêtre de maintenance, la dernière tâche et les boutons de tâches |
| Températures, Alimentation et refroidissement | Température du processeur et du SSD, bridage § Ventilateur, tension d'entrée et consommation sur un Pi 5, énergie consommée |
| Réseau, Serveurs DNS | Liaison Ethernet et source d'alimentation § Où Pi-hole envoie ses questions § dnscrypt-proxy avec chaque serveur chiffré, son temps de réponse et le plus rapide |
| Blocklists, Queries | Domaines bloqués et dernière mise à jour de gravity § Queries et part bloquée sur la période, comptées en direct toutes les 15 secondes § Domaines les plus bloqués et appareils les plus actifs |
| État du stockage, Backups | Écritures et erreurs de la carte SD, usure et erreurs du SSD § Le dernier backup de configuration, où il a été copié, Télécharger et Sauvegarder maintenant |
| Matériel, Périphériques | Modèle, carte, processeur, mémoire, firmware, stockage et système § Appareils USB et PCIe, HAT, écrans, caméras, Wi-Fi, Bluetooth et ports réseau |

### Sur un téléphone

Sur un écran étroit, la page commence par une ligne par Pi : le point, si le DNS répond, la température et si des mises à jour attendent. Touchez une ligne pour aller à sa carte. Les sections des cartes sont repliées sous leurs titres, touchez un titre pour l'ouvrir ou le fermer. La page se souvient des sections ouvertes. Les boutons de période sont sur une ligne qui défile latéralement.

### Graphiques

Choisissez une période en haut, de 6 heures à un an, ou vos propres dates. Les périodes de plus de 8 jours montrent des moyennes horaires, et la valeur la plus haute de chaque légende reste le vrai pic. Passez le pointeur sur un graphique pour lire les valeurs exactes.

- **Queries dans le temps** montre les queries de tous les Pi ensemble par heure, ou par jour pour les longues périodes, avec la part bloquée.
- **Température** montre chaque Pi avec les lignes d'avertissement et d'alarme.
- **Réponses DNS** montre une bande verte, rouge ou grise par Pi. Gris signifie aucune donnée, en général parce que le Pi était éteint ou redémarrait.
- **Temps de résolution** montre, pour chaque Pi, le temps qu'il met à résoudre un nom jamais vu.
- **Services DNS publics** montre Quad9, Google et Cloudflare testés depuis votre ligne, en chiffré et sur le port 53 ordinaire. Les marques rouges en bas sont des tests sans réponse. Si les tests chiffrés répondent et ceux du port 53 échouent, quelque chose sur votre ligne bloque le DNS ordinaire.

### Appareils bavards, événements et icône de l'onglet

**Appareils bavards sur cette période** liste tout appareil qui demande le même nom bloqué des centaines de fois par jour, et tout appareil qui recherche par nom chaque adresse de votre réseau, comme le fait un scanner réseau. Chaque ligne dit ce qui le cause généralement et que faire. Cliquez sur un appareil pour voir les noms qu'il demande le plus.

Le tableau du bas liste les pannes, lacunes, redémarrages et failovers de la période. L'onglet du navigateur montre un point par Pi aux couleurs des cartes, et son titre compte les Pi qui demandent de l'attention.

## Les tâches et leurs protections {#tasks}

Toute tâche qui peut interrompre le DNS ne démarre que si un autre Pi du même site répond au DNS, et une seule tâche tourne à la fois sur un site. Les Pi qui prennent le relais sont tirés des paramètres du Pi lui-même, si bien qu'une page web ne peut pas détourner la vérification. Les opérateurs et les admins peuvent lancer des tâches, les lecteurs non.

| Bouton | Ce qui se passe | Protections |
|---|---|---|
| Actualiser | Une nouvelle mesure de ce Pi. | Pas de connexion nécessaire § Au plus toutes les 15 secondes |
| Mettre à jour gravity maintenant | Télécharge de nouveau les blocklists. Le DNS continue de fonctionner. | Pas dans les 5 minutes suivant la dernière mise à jour § Pas pendant une autre tâche |
| Mettre à niveau Pi-hole | Lance `pihole -up`. Le DNS de ce Pi s'arrête une à deux minutes. | Un autre Pi du site répond au DNS § Vérifie le DNS ensuite |
| Rechercher des mises à jour | Actualise les listes de paquets, n'installe rien. | Mêmes vérifications |
| Installer les mises à jour système | Une mise à niveau complète qui garde vos fichiers de configuration. | Un autre Pi du site répond au DNS § Indique quand un redémarrage est nécessaire |
| Mettre à jour le firmware de démarrage | Sur un Pi 4 ou Pi 5, écrit un firmware plus récent pendant un redémarrage. Affiché seulement si une mise à jour existe. | Un autre Pi du site répond au DNS § Ne coupez pas le courant pendant ce redémarrage |
| Mettre à jour les conteneurs | Tire des images plus récentes pour chaque conteneur Docker Compose et redémarre ceux qui ont changé. | Un autre Pi du site répond au DNS § Vérifie le DNS ensuite |
| Synchroniser maintenant | Sur le Pi qui fait tourner nebula-sync, copie aussitôt paramètres, listes et enregistrements DNS locaux vers les autres Pi. | Attend que nebula-sync signale la réussite § Vérifie ensuite que chaque autre Pi du site répond |
| Exercice de failover | Sur le Pi qui détient l'adresse partagée, mesure la reprise, voir [Prouver la résilience](#proof). | keepalived est toujours relancé |
| Mettre à jour le dashboard | Installe la dernière version de DNS Pair Watch depuis GitHub, en gardant tout ce que vous avez réglé. | N'installe qu'une version signée avec la clé de publication § Le DNS n'est pas affecté |
| Serveurs proxy, Appliquer | Choisit les serveurs chiffrés que dnscrypt-proxy peut utiliser. | Remet la liste précédente si le DNS ne répond pas ensuite |
| Redémarrer | Redémarre le Pi. Il est hors réseau environ une minute. | Un autre Pi du site répond au DNS |
| Sauvegarder maintenant, Télécharger | Fait un backup Teleporter, ou télécharge l'un des 14 derniers. | Les backups ne sont lisibles que par le dashboard |

Mettez à jour un Pi, attendez que sa carte affiche terminé, et seulement ensuite le suivant. La page refuse une deuxième tâche tant qu'une autre tourne. Un Pi seul sur son site peut toujours faire des backups et mettre à jour le dashboard, mais les tâches qui interrompent le DNS attendent qu'il ait un partenaire. Le bouton **Pi-hole** de chaque carte ouvre l'interface web Pi-hole de ce Pi. **Terminal** ouvre le terminal de votre ordinateur avec `ssh` vers ce Pi, avec l'utilisateur SSH des paramètres.

Si vous n'êtes pas connecté quand vous appuyez sur un bouton de tâche, la connexion s'ouvre et indique quelle tâche attend. La tâche démarre dès que vous êtes connecté, et un message en haut de la page confirme son lancement.

## Rechercher, autoriser et bloquer un nom {#lookup}

Sous **Rechercher un nom**, tapez un nom comme example.com et appuyez sur **Rechercher**. Chaque Pi répond alors pour lui-même : s'il bloque le nom ou y répond, en combien de temps, et lesquelles de ses blocklists, allowlists et règles propres contiennent le nom, règles regex comprises. Une différence entre les Pi se voit aussitôt, par exemple quand un seul d'entre eux a une règle.

Un opérateur ou un admin voit des boutons sous la réponse. **Autoriser sur chaque Pi** et **Bloquer sur chaque Pi** ajoutent le nom avec les commandes de Pi-hole, `pihole allow` et `pihole deny`, sur chaque Pi. Quand un Pi a déjà une telle règle, un bouton la retire de nouveau sur chaque Pi. Pi-hole recharge ses listes sans arrêter le DNS, cela fonctionne donc aussi sur un Pi seul sur son site, et chaque changement figure dans l'audit trail. Dans **Appareils bavards**, **rechercher** à côté d'un nom bloqué remplit le nom pour vous.

## Trafic suspect {#threats}

Sous les appareils bruyants, **Trafic suspect sur cette période** liste les appareils dont les questions DNS ressemblent à l'un de quatre comportements.

- **Noms générés par machine.** Un logiciel malveillant qui cherche son serveur de contrôle essaie chaque jour beaucoup de noms d'apparence aléatoire, dont la plupart n'existent pas. Un appareil apparaît quand il a demandé au moins dix tels noms en une journée et que la plupart sont revenus comme inexistants.
- **Tunnel DNS possible.** Des données peuvent quitter un réseau cachées dans des questions DNS, sous forme d'une suite de noms longs, aléatoires et toujours différents sous un même domaine, souvent avec des demandes d'enregistrements TXT. Un appareil apparaît quand il a envoyé beaucoup de tels noms sous un même domaine.
- **Newly Registered Domain.** Un domaine enregistré ces dernières semaines. Voir [Sécurité](#security).
- **Contact régulier.** Le même nom inhabituel demandé à intervalle strict. Seulement affiché, jamais signalé par une alerte.

Les antivirus, filtres de courrier, réseaux de diffusion de contenu et recherches inverses font des choses semblables exprès et sont exclus. Un résultat mérite un coup d'œil, pas un verdict : ouvrez l'appareil pour voir tout ce qu'il a demandé, et recherchez le nom. Quand vous savez qu'un domaine est inoffensif, un admin appuie sur **Ignorer** et chaque Pi l'écarte dès lors. **surveiller à nouveau** annule cela.

Une alerte peut être envoyée quand un appareil montre un trafic suspect, une fois par appareil et par comportement chaque mois. Dans Home Assistant, le nombre de résultats du dernier jour est un capteur.

Chaque constat montre sa technique MITRE ATT&CK. **Quarantine** à côté d'un constat met cet appareil en quarantine sur chaque Pi.

## Langue et couleurs {#language}

Le dashboard et cette aide existent en anglais, allemand, français, italien, espagnol et grec, et chaque langue a sa propre page d'aide. Choisissez la langue en bas du menu, chaque navigateur retient son choix. La première fois, la page suit la langue de votre navigateur. Dates, nombres et durées suivent la langue. Les noms, domaines et adresses venant des Pi restent tels quels. Clair, Sombre ou Système règle les couleurs.

@ Administration

## Paramètres {#settings}

Ouvrez **Paramètres** dans le menu. L'enregistrement nécessite un admin. Chaque Pi garde sa propre copie des paramètres, enregistrez donc sur chaque Pi.

| Paramètre | À quoi il sert |
|---|---|
| Nom | Comment le Pi s'appelle sur sa carte et dans les graphiques. |
| Rôle | Un court libellé comme Master ou Backup, utilisé dans les légendes, les boutons et le tableau des événements. |
| Adresse | L'adresse IPv4 ou IPv6 fixe du Pi. Les adresses IPv6 s'écrivent comme d'habitude, par exemple `fd00::10`. |
| Nom DNS | Seulement pour un certificat Let's Encrypt : un nom complet comme pihole.example.org, voir [HTTPS](#https). |
| Utilisateur SSH | L'utilisateur du bouton Terminal, par exemple `pi`. |
| Site | Le lieu auquel appartient le Pi. Les Pi d'un même site se remplacent. |
| Adresse partagée | Une par site : l'adresse keepalived que votre routeur distribue comme serveur DNS et qui passe à un autre Pi du site quand l'un tombe en panne. Laissez vide si vous n'en utilisez pas. |
| Températures d'avertissement et d'alarme | À partir de l'avertissement, les valeurs s'affichent en rouge. L'alarme est une ligne sur le graphique et le seuil des alertes. Un Pi se bride à 80 °C. |
| Port et HTTPS | Où le dashboard écoute et s'il chiffre. Les changer redémarre le dashboard, et la page passe à la nouvelle adresse. |
| Chacun doit se connecter | Cache le dashboard à toute personne non connectée. |

**Ajouter un Pi** ajoute un Pi, jusqu'à huit, et **Retirer ce Pi** en retire un. Un nouveau nom de site reçoit aussitôt son propre champ d'adresse partagée.

## Utilisateurs, rôles et connexion à deux facteurs {#users}

Quiconque modifie quelque chose se connecte sous son propre nom, pour que l'audit trail montre qui a fait quoi. **Se connecter** vous connecte sur chaque Pi pour 12 heures. La session est gardée dans ce navigateur et envoyée avec chaque demande, jamais comme cookie, si bien qu'aucun autre site ne peut agir en votre nom.

| Rôle | Peut |
|---|---|
| lecteur | Voir le dashboard |
| opérateur | Tout ce qu'un lecteur peut § Lancer des tâches, redémarrer un Pi, synchroniser, faire et télécharger des backups |
| admin | Tout ce qu'un opérateur peut § Modifier paramètres et certificats § Gérer utilisateurs, alertes, backups, maintenance et intégrations § Lire et exporter l'audit trail |

Un admin gère les utilisateurs sous **Utilisateurs**. Chaque modification est enregistrée sur chaque Pi. Il y a toujours au moins un admin, et personne ne peut se supprimer soi-même. Les mots de passe ont au moins 8 caractères et ne sont stockés que sous forme de hachages PBKDF2 salés. Cinq mots de passe erronés bloquent cet utilisateur 15 minutes, et dix depuis une adresse bloquent cette adresse. Un admin peut lever un blocage sous **Utilisateurs**.

### Connexion à deux facteurs

Sous **Mon compte**, chacun peut ajouter à son mot de passe un code d'une application d'authentification : Microsoft Authenticator, Google Authenticator, 1Password et toute application qui affiche des codes à six chiffres. Appuyez sur **Configurer la connexion à deux facteurs**, puis dans Microsoft Authenticator choisissez **Ajouter un compte**, **Autre compte** et scannez le code, ou choisissez **Entrer le code manuellement** et tapez la clé. Saisissez le code affiché par l'application pour l'activer.

La page affiche alors huit codes de récupération, une seule fois. Gardez-les en lieu sûr : chacun vous connecte une fois à la place d'un code si vous perdez votre téléphone. Un code de l'application n'est accepté qu'une fois et pendant environ une minute, les horloges des Pi doivent donc être justes. Un admin peut désactiver la connexion à deux facteurs de quelqu'un sous **Utilisateurs**.

### Mot de passe oublié ou compte bloqué

Sur le Pi, définissez un nouveau mot de passe admin et levez tous les blocages, puis faites de même sur les autres Pi :

```
sudo DPW_PASSWORD='a-new-password' python3 /usr/local/lib/dnspairwatch/dpw_sec.py set-user admin admin
sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py unlock
sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py mfa-off admin
```

### Les mêmes utilisateurs sur chaque Pi

Chaque modification d'un utilisateur est envoyée à chaque Pi où vous êtes connecté. Le panneau **Utilisateurs** compare aussi une empreinte des utilisateurs, mots de passe, rôles et réglages à deux facteurs de chaque Pi. S'ils diffèrent, par exemple après l'installation d'un Pi neuf ou remplacé avec son propre mot de passe admin, le panneau le signale et propose de **copier les utilisateurs** du premier Pi **sur chaque autre Pi**. Connectez-vous d'abord sur le nouveau Pi avec le mot de passe donné à son installation, puis appuyez sur le bouton. La copie comprend les empreintes des mots de passe et les secrets à deux facteurs, chacun se connecte donc partout comme avant. Les utilisateurs qui n'existaient que sur l'autre Pi y sont supprimés et déconnectés. La copie est refusée si elle laissait un Pi sans admin ou vous retirait votre propre rôle d'admin.

## Alertes {#alerts}

Un admin règle les alertes sous **Alertes** et les enregistre sur chaque Pi. Chaque Pi vérifie une fois par minute si le DNS répond sur lui-même et sur chaque autre Pi, s'il chauffe au-delà de la ligne d'alarme, si l'adresse partagée est passée chez lui, si nebula-sync a échoué, si son stockage signale de l'usure ou des erreurs, si une fenêtre de maintenance a échoué et si un certificat expire dans les trois semaines. Comme chaque Pi surveille les autres, une alerte arrive même quand un Pi est complètement hors service, et un seul Pi l'envoie : le premier de la liste qui répond encore.

Un problème reçoit un message, un rappel toutes les quelques heures tant qu'il dure, et un message de retour à la normale quand il se termine. Une période de silence et un plafond horaire empêchent une mauvaise heure d'inonder votre téléphone. **Envoyer un test** vérifie les canaux enregistrés.

Deux options de plus : une alerte quand les blocklists de Pi-hole n'ont pas été mises à jour depuis plus d'une semaine, ce qui signifie en général que sa mise à jour hebdomadaire échoue, et un résumé chaque lundi matin où chaque Pi dit comment s'est passée sa semaine : DNS répondu, queries et part bloquée, le moment le plus chaud, les mises à jour en attente, son dernier backup, son audit trail et si les autres Pi répondent.

Les contrôles de sécurité ajoutent leurs propres alertes, chacune avec son interrupteur : quelque chose change sur un Pi lui-même, le DHCP ou le routeur distribue un autre serveur DNS, un nouvel appareil commence à utiliser les Pi, un appareil cesse d'interroger les Pi, un nom canary est demandé, une Newly Registered Domain est utilisée (éteinte par défaut) et un vulnerability scan est terminé. Voir [Sécurité](#security).

| Canal | Comment le configurer |
|---|---|
| ntfy | Installez l'application ntfy et abonnez-vous à un sujet difficile à deviner § Saisissez le même sujet ici, le serveur reste https://ntfy.sh si vous n'avez pas le vôtre |
| Telegram | Écrivez à @BotFather, envoyez /newbot et copiez le token § Envoyez un message à votre bot, ouvrez https://api.telegram.org/bot<token>/getUpdates et copiez l'ID de chat |
| E-mail | Toute boîte qui permet SMTP, par exemple smtp.office365.com, port 587 avec STARTTLS § Beaucoup de fournisseurs exigent un mot de passe d'application |
| WhatsApp | Utilise CallMeBot, une passerelle gratuite pour usage personnel § Ajoutez +34 644 66 32 62 à vos contacts et envoyez-lui : I allow callmebot to send me messages § Saisissez la clé API de sa réponse et votre numéro avec l'indicatif du pays |

Tokens, mots de passe et clés restent sur les Pi et s'affichent en étoiles sur la page. Chaque alerte envoyée, et chaque échec d'envoi, figure dans l'audit trail.

### Autres canaux

| Canal | Comment le configurer |
|---|---|
| Viber | L'API des bots Viber demande votre propre bot, que Viber approuve sur demande § Viber facture un forfait mensuel pour les bots créés depuis février 2024 § Saisissez le token du bot et votre identifiant Viber, que le bot reçoit quand vous lui écrivez la première fois |
| Slack | Dans Slack, créez une app avec Incoming Webhooks pour le salon § Collez l'adresse du webhook, qui commence par https://hooks.slack.com |
| Microsoft Teams | Dans le canal, ouvrez Workflows et ajoutez le modèle Post to a channel when a webhook request is received § Collez l'adresse qu'il vous donne § L'alerte arrive sous forme de carte |
| Discord | Paramètres du salon, Intégrations, Webhooks, Nouveau webhook § Collez son adresse |
| Gotify | Créez une application sur votre serveur Gotify § Saisissez l'adresse du serveur et le token de l'application |
| Pushover | Saisissez votre clé utilisateur et le token d'une application créée sur pushover.net |
| PagerDuty | Ajoutez une intégration Events API v2 à un service § Saisissez sa clé d'intégration § Un problème ouvre un incident et son message de retour à la normale résout ce même incident |
| Webhook | Tout ce qui accepte un POST JSON, comme n8n, Node-RED ou votre propre script § Le message contient le titre, le texte, l'urgence, le type de problème et l'heure § Un token Bearer peut être ajouté |
| Home Assistant | Envoie aussi chaque alerte par MQTT, voir [Home Assistant et autres systèmes](#integrations) |

## Home Assistant et autres systèmes {#integrations}

Un admin les configure dans **Intégrations** et les enregistre sur chaque Pi.

### Home Assistant par MQTT

Renseignez le broker, en général le module Mosquitto de Home Assistant, avec son utilisateur et son mot de passe, et appuyez sur **Tester le broker**. Chaque Pi apparaît alors de lui-même dans Home Assistant comme un appareil, par la découverte MQTT, avec ces capteurs : DNS répond, détient l'adresse partagée, problème (avec les problèmes actuels en attributs), température du processeur, temps de réponse DNS, queries et blocages du jour, part bloquée, mises à jour système en attente, actif depuis, noms suspects du jour et dernière alerte. Chaque Pi rend compte toutes les deux minutes, et ses capteurs deviennent indisponibles dix minutes après son dernier rapport, c'est ainsi qu'un Pi en panne y apparaît.

Cochez **Envoyer aussi les alertes par MQTT** dans **Alertes**, et chaque alerte arrive aussi sur le sujet `dnspairwatch/<Pi>/alert` en JSON, prête pour une automatisation, par exemple faire clignoter une lampe ou parler une enceinte.

### Heartbeat

Un Pi privé de courant ou de ligne ne peut pas envoyer d'alerte. Le **heartbeat** couvre ce cas : toutes les deux minutes, tant que le DNS répond, chaque Pi appelle une adresse que vous lui donnez, par exemple une vérification sur healthchecks.io ou une sonde push dans Uptime Kuma. Quand les appels cessent, ce service vous prévient. Donnez à chaque Pi sa propre vérification pour savoir lequel s'est arrêté.

### Surveillance de disponibilité, Prometheus et Grafana

`/api/health` répond 200 sur chaque Pi tant qu'il répond au DNS et que sa dernière mesure est récente, et 503 sinon, sans connexion. `/metrics` donne les mesures au format Prometheus. Le dépôt contient un dashboard prêt pour Grafana, `contrib/grafana-dashboard.json`, et des règles d'alerte pour Prometheus, `contrib/prometheus-rules.yml`. L'envoi syslog vers un SIEM est décrit dans [L'audit trail](#audit).

### Alertes et constats vers un SIEM

Le syslog sous **Intégrations** envoie chaque entrée d'audit. Cochez **Envoyer aussi chaque alerte et constat** et les alertes, retours à la normale et constats suivent, chacun en objet JSON avec le type, une gravité de 0 à 10, le texte et ses techniques MITRE ATT&CK. Choisissez le format JSON ou CEF, que lisent ArcSight, QRadar et Microsoft Sentinel. Splunk reçoit les mêmes événements par son HTTP Event Collector (HEC) : indiquez son adresse et son token puis appuyez sur **Envoyer un événement de test**. Pour un agent Wazuh ou Elastic installé sur les Pi, cochez le fichier JSON lines, écrit dans `/var/lib/dnspairwatch/events/events.jsonl` avec rotation à 10 Mo. Le dépôt contient un decoder Wazuh, des règles et les étapes dans `contrib/wazuh`.

### Réputation des domaines

Avec une Auth-Key abuse.ch gratuite (sur auth.abuse.ch) ou une clé API VirusTotal gratuite, **Vérifier sa réputation** sous un nom recherché demande à URLhaus, ThreatFox et VirusTotal ce qu'ils en savent. Seul le nom recherché est envoyé.

## Des backups en plusieurs lieux {#backups}

Chaque Pi garde ses 14 derniers backups de configuration sur son propre disque. Cette copie disparaît avec le disque, c'est pourquoi un admin peut ajouter jusqu'à six destinations sous **Backups**. Chaque backup, celui de la nuit et **Sauvegarder maintenant**, est copié vers chaque destination activée, et chaque copie est vérifiée à son arrivée. **Tester** envoie un petit fichier, le vérifie et le supprime. Chaque destination garde les copies les plus récentes de chaque Pi, 30 sauf autre choix, si bien que tous les Pi peuvent partager un dossier.

| Destination | Comment la configurer |
|---|---|
| Partage NAS (SMB) | Créez sur le NAS un dossier partagé et un utilisateur qui peut y écrire § Saisissez l'adresse du NAS, le partage, le dossier, l'utilisateur et le mot de passe |
| Autre machine (rsync via ssh) | Enregistrez la destination une fois, puis rouvrez Backups : la clé de chaque Pi s'affiche § Ajoutez cette ligne à `~/.ssh/authorized_keys` de l'utilisateur sur cette machine, puis appuyez sur Tester |
| Cloud (rclone) | Sur le Pi : `sudo apt install rclone`, puis `sudo rclone config` et créez un remote § Pour SharePoint ou OneDrive choisissez onedrive, répondez Non à la configuration automatique, lancez `rclone authorize "onedrive"` sur votre ordinateur et recollez le résultat § Google Drive, Dropbox, S3, Backblaze et bien d'autres fonctionnent de la même façon |
| Un dossier sur ce Pi | Une clé USB ou un second disque sous /mnt ou /media § Protège d'un fichier endommagé, pas de la perte du Pi |

Cochez **Chiffrer avant de quitter le Pi** pour toute destination que vous ne contrôlez pas entièrement. La copie est alors chiffrée en AES 256 avec votre phrase secrète, et seule cette phrase l'ouvre :

```
openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -in backup.zip.enc -out backup.zip
```

Gardez la phrase secrète ailleurs que sur les Pi.

## Fenêtre de maintenance {#maint}

Sous **Maintenance**, un admin choisit un jour, une heure et les mises à jour qui tournent alors : mises à jour système, Pi-hole, conteneurs Docker, firmware de démarrage et DNS Pair Watch lui-même. Chaque passage commence par un backup de configuration et se termine par un redémarrage quand les mises à jour l'exigent.

Sur chaque site, les Pi passent l'un après l'autre. Les Pi qui ne servent pas le réseau passent d'abord, celui qui détient l'adresse partagée en dernier. Chaque Pi suivant commence après l'attente réglée, 45 minutes par défaut, et seulement quand chaque Pi avant lui a fini en bonne santé et répond au DNS. Sinon il saute cette fenêtre, et une alerte dit pourquoi. Une étape en échec arrête le passage de ce Pi. Les sites ne s'attendent pas. Chaque carte montre comment s'est passée sa dernière fenêtre, et chaque étape figure dans l'audit trail.

## Historique des paramètres {#history}

Chaque modification enregistrée dans Paramètres, Alertes, Backups, Maintenance et Intégrations garde une version, les 60 dernières sur chaque Pi. Sous **Historique des paramètres**, vous voyez qui a changé quoi et quand, comparez toute version avec maintenant et la restaurez. Restaurer garde d'abord les paramètres actuels comme version, vous pouvez donc toujours revenir en arrière. **Exporter les paramètres** les télécharge en fichier, et **Importer un fichier** applique un tel fichier à chaque Pi, ce qui est aussi le moyen le plus rapide de configurer de nouveaux Pi de la même façon. Mots de passe, tokens et clés ne quittent jamais les Pi : un fichier exporté contient des étoiles à la place, et une restauration ou un import garde ceux qui sont réglés. Les utilisateurs n'en font pas partie.

## Vue centrale {#central}

La **Vue centrale** montre plusieurs installations côte à côte, par exemple les logements de votre famille ou les bureaux dont vous vous occupez, chacune avec ses Pi, s'ils répondent au DNS, leurs problèmes, les queries par jour et la version.

1. Sur chaque installation à surveiller, connectez-vous comme admin, ouvrez **Intégrations** et appuyez sur **Créer un token pour une vue centrale**. Copiez l'adresse et le token affichés. Le token ne lit qu'un résumé et ne peut rien faire d'autre.
2. Sur votre propre installation, ouvrez **Vue centrale**, appuyez sur **Ajouter une installation**, donnez un nom, l'adresse et le token, puis appuyez sur **Enregistrer sur ce Pi**.
3. Appuyez sur **Les interroger maintenant** pour les voir aussitôt. Ensuite ce Pi interroge chacune toutes les deux minutes.

C'est ce Pi qui interroge, pas votre navigateur, la page fonctionne donc partout où vous joignez votre propre dashboard. Au premier contact en HTTPS, il retient le certificat de l'installation et refuse d'envoyer le token à une machine qui en montre un autre par la suite. Après avoir changé de certificat là-bas exprès, appuyez sur **Oublier son certificat**. Joignez les installations ailleurs par un VPN comme WireGuard ou Tailscale, jamais en ouvrant un port vers internet. Une alerte peut être envoyée quand une installation est injoignable ou qu'un de ses Pi cesse de répondre au DNS.

@ Résilience et preuves

## Failover avec keepalived {#failover}

Avec une adresse partagée, votre routeur distribue une seule adresse DNS, et keepalived la déplace vers un autre Pi quand celui qui la détient tombe en panne. DNS Pair Watch peut la mettre en place pour vous. Lancez l'installateur avec `DPW_FAILOVER=1` sur chaque Pi du site :

```
sudo DPW_FAILOVER=1 DPW_PASSWORD='...' bash install.sh
```

Il installe keepalived et écrit `/etc/keepalived/keepalived.conf` à partir des paramètres. Le premier Pi du site dans les paramètres est le principal. Les autres sont des secours, dans l'ordre de la liste. Les Pi se parlent directement, sans multicast. Toutes les quelques secondes, keepalived lance une vérification qui ne compte un Pi comme sain que tant que `pihole-FTL` tourne et répond à une question DNS. Un Pi dont le DNS s'est arrêté cède donc l'adresse même si le Pi lui-même tourne encore. Le Pi principal reprend l'adresse 60 secondes après être redevenu sain, pour qu'elle ne fasse pas d'aller-retour.

> La sécurité passe d'abord, car une erreur coupe le DNS de toute la maison. La mise en place refuse de démarrer quand l'adresse partagée répond déjà sur le réseau et que ce n'est pas l'un de vos Pi. Elle n'écrase jamais une configuration keepalived qu'elle n'a pas écrite, sauf si vous réglez `DPW_FAILOVER_REPLACE=1`, et elle en garde alors une copie à côté. Testez-la sur vos Pi, puis faites un exercice de failover.

La ligne **keepalived** de chaque carte indique si le Pi détient l'adresse partagée, est en attente ou en défaut, et si keepalived a été configuré par DNS Pair Watch ou par vous. `install.sh --uninstall` retire une configuration qu'il a écrite, remet celle que vous aviez avant et laisse intacte une configuration qu'il n'a pas créée. Pour voir ce que la mise en place ferait sans rien changer :

```
sudo python3 /usr/local/lib/dnspairwatch/dpw_failover.py check
```

Le failover DHCP n'en fait pas partie. nebula-sync copie les paramètres de Pi-hole entre les Pi.

## Prouver la résilience {#proof}

### Exercice de failover

Sur le Pi qui détient l'adresse partagée, **Exercice de failover** met keepalived en pause et mesure le temps qu'un autre Pi met à répondre au DNS sur l'adresse partagée. Il attend cinq secondes pour confirmer que le DNS tient, relance keepalived et mesure le retour. keepalived est toujours relancé, quoi qu'il arrive. La carte montre le dernier exercice. Faites-le une fois par mois : il transforme « ça devrait basculer » en un résultat mesuré.

### Rapport de disponibilité

Sous **Rapport**, un admin choisit un mois et voit, ou télécharge en PDF, la disponibilité DNS, chaque panne avec sa durée, le temps moyen de rétablissement, chaque déplacement d'une adresse partagée, chaque exercice de failover et chaque tâche de maintenance et modification de tous les audit trails. Un site compte comme disponible dans une tranche de 2 minutes quand au moins un de ses Pi a répondu à sa vérification DNS. Avec plusieurs sites, le service ne compte comme disponible que si chaque site qui a rendu compte était disponible, et le rapport montre aussi chaque site. Une empreinte SHA-256 des chiffres est inscrite dans l'audit trail quand le PDF est créé, pour qu'une copie puisse être vérifiée plus tard. Pour un rapport complet, chaque Pi doit être joignable et vous devez être connecté sur chacun.

### Supervision et SIEM

Chaque Pi sert des métriques Prometheus sur `/metrics` : DNS disponible, temps de résolution, température, adresse partagée, queries des dernières 24 heures, backups, nebula-sync et intégrité de l'audit trail. Sous **Intégrations**, un admin crée un token de métriques que Prometheus envoie comme token Bearer. Là, chaque entrée d'audit peut aussi partir par syslog (RFC 5424, UDP ou TCP) vers Wazuh, Splunk, Graylog ou un autre SIEM, ce qui garde aussi une copie de l'audit trail hors des Pi.

Pour un outil de surveillance comme Uptime Kuma, `/api/health` répond 200 tant que le Pi répond au DNS et que sa dernière mesure date de moins de dix minutes, et 503 sinon. Il ne demande pas de connexion et n'indique rien d'autre.

## L'audit trail {#audit}

Chaque Pi enregistre chaque connexion, échec de connexion et blocage, chaque tâche avec qui l'a demandée et comment elle s'est terminée, chaque modification de paramètres, d'utilisateurs et de certificats, chaque téléchargement de backup et chaque mise à jour. Chaque entrée porte le hachage de la précédente, si bien que modifier, supprimer ou insérer une entrée rompt la chaîne à partir de ce point. **Audit trail** montre les entrées les plus récentes avec le résultat de cette vérification, et exporte tout le registre en CSV ou en lignes JSON. Gardez des exports réguliers ailleurs : quelqu'un avec tous les droits sur un Pi pourrait réécrire sa chaîne, mais pas les copies que vous détenez déjà.

Quand le journal d'un Pi dépasse 10 Mo, il est compressé dans une archive scellée placée à côté, et la chaîne continue dans un nouveau fichier. L'empreinte de chaque archive et le dernier maillon de la chaîne sont conservés dans `anchor.json`, si bien que la vérification remarque une archive modifiée ou supprimée. Les exports et le rapport PDF lisent toujours les archives, et `sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py verify --full` parcourt en plus chaque archive ligne par ligne.

@ Sécurité

## Sécurité {#security}

Un admin ouvre **Sécurité** dans la barre latérale. Les Pi voient chaque nom qu'un appareil demande et ce qui se passe sur les Pi eux-mêmes. Ce n'est ni un EDR ni un SIEM : rien ici ne peut voir à l'intérieur d'un portable ou d'un téléphone. Il repère ce que le DNS révèle, réagit au niveau du DNS et transmet tout à votre SIEM si vous en avez un. Chaque constat indique sa technique MITRE ATT&CK, pour qu'un SIEM le classe au bon endroit.

### Surveillance des Pi

Toutes les deux minutes, chaque Pi se contrôle lui-même en root et garde ce qu'il savait la dernière fois là où seul root peut le modifier. Une alerte part quand :

- quelqu'un se connecte en SSH depuis une adresse que ce Pi n'a jamais vue, ou qu'il y a beaucoup de connexions SSH échouées en dix minutes (dix par défaut),
- un utilisateur entre dans les groupes sudo, que les règles sudo changent ou qu'une clé SSH est ajoutée à un compte,
- le mot de passe admin, le mot de passe d'application ou le secret à deux facteurs de Pi-hole change,
- les adlists ou les serveurs DNS upstream de Pi-hole changent sans que le dashboard l'ait demandé. Un changement fait depuis le dashboard est noté mais pas signalé. Un changement copié par nebula-sync apparaît aussi sur le backup.

Le premier passage ne fait qu'apprendre ce qui existe, l'installation ne déclenche donc jamais d'alerte.

### Réseau

Toutes les 30 minutes, chaque Pi demande aux serveurs DHCP du réseau ce qu'ils distribueraient, avec une adresse inventée qui ne prend jamais de bail, et lit quels serveurs DNS le routeur annonce pour IPv6. Une alerte part quand le DHCP distribue un serveur DNS qui n'est pas l'un des Pi, quand un second serveur DHCP répond, ou quand les annonces de routeur IPv6 citent un autre serveur DNS. Les mises à jour du firmware des routeurs remettent souvent ce réglage à zéro sans prévenir, et toute la maison contourne alors Pi-hole. Les adresses acceptables, comme les adresses IPv6 des Pi, vont dans les paramètres.

Le même tableau montre les protections de Pi-hole contre les appareils qui passent discrètement à un autre resolver : le domaine canary de Firefox, iCloud Private Relay et les designated resolvers. **Activer** allume sur chaque Pi celle qui est éteinte.

### Appareils

Toutes les 30 minutes, chaque Pi regarde par ARP quels appareils sont présents sur ses réseaux locaux, ainsi un appareil qui n'utilise jamais les Pi apparaît aussi. Trois listes suivent :

- **N'interrogent plus les Pi** : un appareil présent depuis des heures, qui interrogeait les Pi et n'en a interrogé aucun depuis 12 heures (le réglage). Il utilise très probablement un autre serveur DNS ou DNS over HTTPS. Une télé en veille peut aussi apparaître ici, alors **Ignorer** une fois que vous savez.
- **Nouveaux appareils** : une adresse MAC que Pi-hole n'a jamais vue commence à poser des questions.
- **Présents mais n'ont jamais interrogé les Pi** : souvent un switch, un point d'accès ou une imprimante. Un téléphone ou un portable ici utilise un autre serveur DNS.

Appuyez une fois sur **Relier les Pi**. Les Pi partagent alors une clé qu'eux seuls connaissent et comparent leurs appareils, ainsi un appareil qui n'interroge qu'un Pi ne paraît pas silencieux sur l'autre. La détection reste toujours partielle, car les Pi ne voient jamais le trafic qui les contourne.

### Quarantine

**Quarantine**, à côté d'un appareil de ces listes, d'un constat suspect ou pour toute adresse saisie, place l'appareil dans un groupe Pi-hole à lui sur chaque Pi. Chaque nom qu'il demande est alors bloqué, sauf une courte allowlist dans les paramètres, par exemple le serveur de mises à jour de votre antivirus. **Libérer** le remet exactement dans les groupes où il était. Quarantine empêche un appareil de trouver ses serveurs par leur nom. Cela n'arrête pas un appareil qui utilise directement des adresses ou un autre serveur DNS, alors débranchez-le ou bloquez-le aussi sur le routeur quand c'est important. Les Pi, l'adresse partagée et le routeur ne peuvent pas être mis en quarantine, et la désinstallation libère d'abord chaque appareil.

Une entrée de l'Allowlist qui commence par `*.`, comme `*.push.apple.com`, laisse passer le nom et tous les noms en dessous. Un appareil en Quarantine est pris sur chaque adresse que les Pi connaissent pour son adresse MAC, et le reste quand il reçoit une nouvelle adresse, car chaque Pi vérifie toutes les deux minutes.

### Blocklists Threat Intelligence

Un clic ajoute une liste entretenue à chaque Pi et met à jour gravity. Les Threat Intelligence Feeds de HaGeZi réunissent les flux d'abuse.ch, de phishing, d'arnaque et de malware en une liste : mini convient à un Pi 3 ou un Zero 2 W, medium est le choix habituel, full demande un Pi 4 ou 5. Choisissez-en une, elles s'incluent les unes les autres. La liste des serveurs DNS chiffrés (DoH, DoT, DoQ) empêche les appareils de contourner Pi-hole avec leur propre DNS chiffré. Pi-hole continue de répondre pendant la reconstruction de gravity.

### Noms canary

Inventez deux ou trois noms qui semblent intéressants pour un intrus, comme `backup-nas.home` ou `vpn-admin.home`, et ajoutez-les dans les paramètres. Rien de légitime ne les demande jamais, donc toute query pour l'un d'eux, ou pour un nom en dessous, déclenche aussitôt une alerte avec l'appareil qui a demandé. Cela ne coûte rien et ne donne presque jamais de fausse alerte.

### Newly Registered Domains et contacts réguliers

Sous **Trafic suspect**, deux autres motifs apparaissent. Un appareil qui utilise un domaine enregistré ces dernières semaines (14 jours par défaut), d'après une liste publique renouvelée chaque jour, est listé, car le phishing et les malwares vivent surtout sur des domaines frais. Cette alerte est éteinte par défaut. Un appareil qui demande le même nom inhabituel à intervalles très réguliers apparaît comme **Contact régulier**, comme un malware qui se signale à son serveur. Les outils de mise à jour et les horloges font pareil, donc ce n'est qu'affiché, jamais signalé par une alerte.

### Export de preuves

Choisissez un appareil et jusqu'à 31 jours, puis appuyez sur **Télécharger les preuves**. Le zip contient chaque query de cet appareil sur le Pi qui sert la page, un manifeste et leur empreinte SHA-256. La même empreinte est inscrite dans l'audit trail, dont la chaîne de hachage montre plus tard que l'export n'a pas été modifié. Les autres adresses du même appareil (la même adresse MAC) sont incluses.

### Vulnerability scan

Pour vos propres réseaux seulement. Indiquez les réseaux à scanner, ou laissez vide pour les réseaux du Pi, choisissez le nombre de ports et cochez la case confirmant que ces réseaux et chaque appareil qui s'y trouve vous appartiennent, ou que vous avez l'autorisation écrite du propriétaire. Dans un bureau, obtenez d'abord cette autorisation par écrit. Scanner des réseaux ou des appareils que vous ne possédez pas ou ne gérez pas est illégal dans de nombreux pays. Le scan utilise nmap, l'installe la première fois et se limite aux plages privées, rien de plus large qu'un /20 et 4096 adresses à la fois, à un rythme modéré. Il liste les ports ouverts risqués sur un réseau domestique ou de bureau, comme Telnet, SMB, RDP, VNC, une API Docker ouverte ou un appareil qui répond lui-même au DNS. Avec la case CVE cochée, le script vulners de nmap recherche aussi les vulnérabilités connues des versions trouvées, ce qui envoie noms de produits et versions à vulners.com.

## Relier ResSec Control {#ressec}

ResSec Control, le produit de Resilience Guard pour la posture de sécurité, peut lire ce que voient les Pi et agir dessus par la link API. Il lit les appareils et les constats, envoie des noms pour les appareils, télécharge l'export de preuves d'un appareil, et met un appareil en Quarantine ou l'en sort. La link API ne répond qu'en HTTPS, sur le port et avec le certificat du Dashboard, et seulement à un token de liaison. Un token de liaison n'ouvre rien d'autre sur le Pi, et un utilisateur connecté ne peut pas utiliser la link API.

1. Activez HTTPS dans **Paramètres**, voir [HTTPS](#https). Sans HTTPS, la link API ne répond pas du tout.
2. Dans **Sécurité**, sous **Systèmes liés**, donnez au token un nom comme `ResSec on NAS`, laissez les quatre scopes cochés et indiquez l'adresse du NAS où tourne ResSec Control, par exemple `192.168.2.10`, pour que le token ne serve que depuis cette adresse. Une date de fin est facultative.
3. Appuyez sur **Créer le token** et copiez-le. Il n'est affiché que cette fois, et le Pi n'en garde que l'empreinte. S'il est perdu, retirez-le et créez-en un autre.
4. Donnez à ResSec Control l'adresse du Pi, le token et l'empreinte du certificat affichée à côté du nom du Pi. ResSec compare cette empreinte avec le certificat qu'il lit et n'envoie rien si elles diffèrent.
5. Une fois les Pi reliés, appuyez sur **Copier vers** à côté du token, pour que le même token serve aussi sur l'autre Pi.

Ce que permet chaque scope :

- `read` : les appareils avec leur état, les constats et alertes, et les appareils en Quarantine.
- `names` : envoyer les noms, propriétaires et niveaux de protection que ResSec tient pour les appareils. Les Pi affichent le nom à côté de l'adresse avec la marque **géré par ResSec** et ne changent jamais Pi-hole pour autant.
- `evidence` : télécharger l'export de preuves d'un appareil sur 31 jours au plus, le même zip que **Télécharger les preuves**. L'audit trail nomme le token.
- `quarantine` : mettre un appareil en Quarantine et l'en sortir. L'Allowlist de ResSec s'ajoute à celle des paramètres, et la liste montre qui l'a demandé et pourquoi, par exemple by john (ResSec).

**Retirer** arrête un token aussitôt. Chaque token créé, chaque Quarantine par un token, chaque demande refusée et chaque retrait va dans l'audit trail avec le nom du token. Un token peut faire 60 demandes par minute.

## HTTPS et l'autorité de certification privée {#https}

Sans HTTPS, le dashboard et votre mot de passe circulent en clair sur votre réseau. C'est acceptable sur un réseau privé de confiance, et HTTPS vaut mieux dès que d'autres personnes ou des appareils invités le partagent.

Cochez **Utiliser HTTPS** dans Paramètres et enregistrez sur chaque Pi. Chaque Pi crée alors sa propre petite autorité de certification et signe un certificat pour ses propres adresses et l'adresse partagée de son site. L'autorité ne peut garantir que des adresses de vos réseaux domestiques et les noms propres de ce Pi, si bien que même quelqu'un qui la volerait ne pourrait imiter aucun autre site. Le Pi renouvelle son certificat un mois avant son expiration, et les appareils qui font confiance à l'autorité acceptent le nouveau sans avertissement.

### Faire confiance à chaque Pi une fois

Ouvrez chaque Pi une fois en HTTPS et acceptez l'avertissement. Puis, dans Paramètres, utilisez **Télécharger l'autorité de certification** pour chaque Pi et faites confiance à ce fichier sur chaque appareil. Vérifiez que l'empreinte SHA-256 affichée correspond à celle que montre votre appareil.

| Appareil | Étapes |
|---|---|
| Mac | Double-cliquez sur le fichier, Trousseaux d'accès l'ajoute § Double-cliquez sur DNS Pair Watch CA, ouvrez Se fier, réglez Lors de l'utilisation de ce certificat sur Toujours approuver § Quittez le navigateur et rouvrez le dashboard |
| iPhone ou iPad | Ouvrez le lien dans Safari et autorisez le téléchargement § Réglages, Général, VPN et gestion de l'appareil, installez le profil § Réglages, Général, Informations, Réglages des certificats, activez la confiance totale |
| Windows | Double-cliquez sur le fichier, Installer le certificat, Utilisateur actuel § Placez-le dans Autorités de certification racines de confiance § Redémarrez le navigateur |

Après avoir changé l'adresse d'un Pi, appuyez sur **Créer de nouveaux certificats**. Une adresse sur le même réseau domestique garde la même autorité. Un certificat ne nomme que des adresses que son autorité peut garantir. Pour couvrir des adresses IPv6 avec une autorité créée avant la version 30, supprimez `/var/lib/dnspairwatch/tls/ca.pem` et `ca.key` sur ce Pi, appuyez sur **Créer de nouveaux certificats** et faites de nouveau confiance à la nouvelle autorité.

Pour utiliser votre propre certificat, installez-le avec `DPW_CERT` et `DPW_KEY`. Un Pi qui ne peut pas charger son certificat revient au HTTP simple, si bien que vous pouvez toujours l'atteindre.

### Let's Encrypt pour un nom à vous

Quand vous joignez le dashboard sous un nom à vous, comme pihole.example.org, un certificat de Let's Encrypt est reconnu par tout navigateur sans rien installer. DNS Pair Watch l'obtient par un enregistrement DNS, aucun port n'a donc à être ouvert vers internet. La zone du nom doit être chez Cloudflare.

1. Dans Cloudflare, créez un token API autorisé à modifier le DNS de cette zone.
2. Dans **Paramètres**, donnez à chaque Pi son **nom DNS**, activez HTTPS et enregistrez sur chaque Pi.
3. Sous **Let's Encrypt**, saisissez le token et, si vous le souhaitez, une adresse électronique pour les avis d'expiration, cochez le Subscriber Agreement après l'avoir lu, et appuyez sur **Obtenir des certificats Let's Encrypt**. Essayez d'abord le service de test si vous voulez vérifier la configuration sans consommer les limites de Let's Encrypt.

Chaque Pi installe certbot si besoin, prouve son nom et redémarre son dashboard. Ouvrez-le ensuite sous son nom. certbot renouvelle le certificat tout seul, et une alerte arrive si un renouvellement échoue. Les Pi se joignent aussi entre eux par ces noms et vérifient les certificats comme pour tout site web.

## Versions signées {#signed}

Chaque version porte une signature, `install.sh.sig`, faite avec la clé de publication de DNS Pair Watch. Chaque Pi garde la moitié publique de cette clé, et **Mettre à jour le dashboard** ainsi que la fenêtre de maintenance n'installent un téléchargement que si sa signature correspond. Pour vérifier à la main un installateur téléchargé :

```
echo 'dpw-release namespaces="dpw-release" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHd05FG0/NP9ELBqe5Dh+iasHjUNvSbMQCBj3oT2/SjN' > allowed_signers
ssh-keygen -Y verify -f allowed_signers -I dpw-release -n dpw-release -s install.sh.sig < install.sh
```

La réponse doit être Good "dpw-release" signature. L'empreinte de la clé est `SHA256:43mBndPgU/3X15CVIcLjbdW6zb6eeeQwJjqHNK3bWoI`.

## Le voir hors de chez soi {#remote}

N'ouvrez jamais le port du dashboard vers Internet sur votre routeur. Utilisez plutôt une liaison réseau privée. Tailscale convient bien : installez-le sur un Pi, annoncez votre réseau domestique comme route de sous-réseau, approuvez-la et installez Tailscale sur votre ordinateur portable ou téléphone. Un VPN WireGuard sur votre routeur fait de même. Des Pi sur des sites différents ont aussi besoin d'une telle liaison entre eux, pour se voir et se surveiller.

Pour ouvrir le dashboard comme une application : dans Safari sur Mac **Fichier**, **Ajouter au Dock**, dans Chrome **Caster, enregistrer et partager**, **Créer un raccourci**, **Ouvrir dans une fenêtre**, dans Edge **Applications**, **Installer ce site en tant qu'application**, et sur iPhone **Partager**, **Sur l'écran d'accueil**.

## Vos données {#data}

- Tout reste sur vos Pi, dans `/var/lib/dnspairwatch`. Rien n'est envoyé à l'auteur ni à aucun autre service, sauf ce que vous activez vous-même : alertes, copies de backup ailleurs, syslog, MQTT, heartbeat et vue centrale.
- Les mesures sont gardées environ 13 mois, moins de 20 Mo par Pi.
- Les décomptes de queries sont lus dans la base de Pi-hole sans la modifier. Le service web peut lire ce seul fichier, les blocklists de Pi-hole pour les recherches, et rien d'autre de Pi-hole.
- Le seul trafic que les Pi créent hors de votre réseau est une query de test toutes les 2 minutes et les tests de trois services DNS publics toutes les 5 minutes. Ils contactent GitHub seulement quand vous mettez à jour le dashboard.
- Votre navigateur demande à GitHub, une fois par chargement de page, si une version plus récente existe, sans aucune information sur vous ou vos Pi.
- Avec les contrôles de sécurité activés, chaque Pi télécharge une fois par jour depuis GitHub la liste des Newly Registered Domains, environ 60 Mo pour 14 jours, et n'en garde que de courtes empreintes. Le contrôle DHCP et le relevé de présence restent sur votre propre réseau. La réputation des domaines et la recherche de CVE du scan n'envoient un nom, ou des noms de produits et versions, que lorsque vous les utilisez.

@ Référence

## L'autodiagnostic {#doctor}

Sur n'importe quel Pi, lancez :

```
sudo dnspairwatch-doctor
```

Il passe en revue tout ce dont DNS Pair Watch dépend et indique pour chaque vérification ok, WARN ou FAIL, avec ce qu'il faut faire. Il vérifie les paramètres et si ce Pi y figure, Pi-hole et le DNS local, les services du dashboard, que le dashboard répond en IPv4 et en IPv6, les mesures et les détails, l'accès à la base des queries, l'horloge, le certificat, la clé de publication, les admins et l'audit trail, l'espace disque, le DNS et la version de chaque autre Pi, keepalived, nebula-sync et les copies de backup. Il ne change rien. `--json` donne la même chose pour un script, et le code de sortie vaut 1 quand quelque chose est cassé. Lancez-le après l'installation, après une mise à jour et chaque fois que quelque chose semble anormal.

## Dépannage {#trouble}

### Une carte indique qu'un Pi est injoignable

Vérifiez que le Pi est allumé et que son adresse dans Paramètres est juste. En HTTPS, ouvrez le lien de la carte et acceptez le certificat. Sur le Pi, `sudo dnspairwatch-doctor` montre ce qui ne va pas.

### Une tâche indique qu'aucun autre Pi de ce site ne répond

Les tâches qui interrompent le DNS ont besoin d'un autre Pi du même site qui répond au DNS. Vérifiez que l'autre Pi tourne et que les deux ont le même site dans Paramètres.

### Les Pi montrent des paramètres ou des versions différents

Lancez le même installateur sur chaque Pi, puis enregistrez les paramètres sur chaque Pi depuis une seule page.

### Les mesures sont anciennes ou manquent

`sudo /usr/local/bin/dnspairwatch-collect` prend une mesure à la main et affiche toute erreur.

### Les codes à deux facteurs sont refusés

L'horloge du Pi est probablement fausse. `timedatectl` l'affiche, et `sudo timedatectl set-ntp true` active la synchronisation de l'heure.

### Chrome n'ouvre pas le dashboard

Tapez l'adresse complète avec `https://`. Avec HTTPS, les Pi ne répondent plus en HTTP simple.

### Une adresse IPv6 ne s'ouvre pas

Écrivez-la entre crochets dans le navigateur, par exemple `http://[fd00::10]:8099`. Une adresse lien-local, qui commence par fe80, n'est pas utilisable.

## Mettre à jour et désinstaller {#update}

Pour mettre à jour, appuyez sur **Mettre à jour le dashboard** sur chaque carte quand une nouvelle version est sortie, ou lancez le nouveau `install.sh` sur chaque Pi, l'un après l'autre. Tout ce que vous avez réglé reste. Pour le retirer, lancez `sudo bash install.sh --uninstall`. Il retire les services et les programmes, ainsi qu'une configuration keepalived qu'il a créée. Votre historique et vos backups restent dans `/var/lib/dnspairwatch` jusqu'à ce que vous supprimiez ce dossier.

Si DNS Pair Watch vient du dépôt apt, **Mettre à jour le dashboard** le met à jour par apt, tout comme votre `sudo apt upgrade` habituel.

## Remplacer un Pi {#replace}

Quand un Pi tombe en panne ou que sa carte SD ou son SSD lâche, les autres Pi de son site continuent de répondre au DNS et le dashboard le montre hors service. Pour mettre un remplaçant à sa place :

1. Installez Raspberry Pi OS sur le nouveau matériel et donnez-lui l'adresse de l'ancien Pi, par une réservation dans le routeur ou une adresse fixe. S'il reçoit une nouvelle adresse, modifiez-la ensuite dans les **Paramètres** des autres Pi.
2. Installez Pi-hole. Si nebula-sync tourne sur le Pi principal, il recopie les listes, les règles et les réglages à son prochain passage. Sinon restaurez le dernier backup Teleporter, qui se trouve dans `/var/lib/dnspairwatch/backups` sur les autres Pi et à chaque endroit indiqué sous **Backups**.
3. Lancez l'installateur avec les mêmes réponses et le même mot de passe admin que sur les autres Pi. Connectez-vous ensuite, ouvrez **Utilisateurs** et appuyez sur **Copier les utilisateurs de** un autre Pi **sur chaque autre Pi**, pour que le nouveau Pi reçoive les utilisateurs, mots de passe et connexion à deux facteurs des autres.
4. Si HTTPS est activé, le nouveau Pi a créé une nouvelle autorité de certification. Faites-lui confiance sur vos appareils, voir [HTTPS](#https), et lancez sur chaque autre Pi `sudo rm /var/lib/dnspairwatch/conf/peer_ca*.pem` pour qu'ils apprennent la nouvelle à leur prochaine mesure.
5. Si DNS Pair Watch a configuré keepalived, lancez l'installateur avec `DPW_FAILOVER=1` pour que le nouveau Pi reprenne son ancienne place dans l'ordre.
6. Lancez `sudo dnspairwatch-doctor` sur chaque Pi du site, puis l'**Exercice de failover**.

L'historique de l'ancien Pi disparaît avec sa carte, sauf si vous avez gardé une copie de `/var/lib/dnspairwatch`. Il en va de même de son audit trail, sauf s'il partait vers un SIEM par syslog, ce qui est une bonne raison d'activer syslog.

## Accessibilité {#a11y}

Le dashboard et cette aide visent le niveau AA des WCAG 2.1 et 2.2, le niveau demandé aux organismes publics européens. Chaque modification est vérifiée automatiquement avec axe-core, en clair et en sombre et dans chaque langue, et la vérification échoue au moindre résultat. Le texte a assez de contraste dans les deux thèmes, chaque champ a une étiquette, un anneau visible montre où se trouve le clavier, un lien tout en haut mène directement au dashboard, les sections repliables sur téléphone fonctionnent au clavier et avec un lecteur d'écran, la langue de la page suit votre choix, et les mouvements s'arrêtent quand votre système demande moins d'animations. Les graphiques ont une courte description, et leurs valeurs sont écrites dans la légende.

Une vérification automatique ne trouve pas tout. Si quelque chose vous gêne, ouvrez une issue sur GitHub et dites ce que vous utilisez, par exemple VoiceOver sur un iPhone.

## Référence des commandes {#commands}

| Commande | Ce qu'elle fait |
|---|---|
| `sudo dnspairwatch-doctor` | L'autodiagnostic |
| `sudo bash install.sh` | Installe ou met à jour |
| `sudo bash install.sh --uninstall` | Retire DNS Pair Watch |
| `sudo /usr/local/bin/dnspairwatch-collect` | Prend une mesure maintenant |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_failover.py check` | Montre ce que ferait la mise en place du failover |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py verify --full` | Vérifie tout l'audit trail, archives comprises |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py unlock` | Lève tous les blocages de connexion |
| `systemctl status dnspairwatch-web` | Montre si le dashboard tourne |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_guard.py tick` | Lance tout de suite la surveillance des Pi et les contrôles réseau |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_guard.py nrd force` | Télécharge tout de suite la liste des Newly Registered Domains |

## Glossaire {#glossary}

| Mot | Signification |
|---|---|
| Site | Un lieu dont les Pi servent les mêmes appareils et se remplacent. |
| Adresse partagée | L'adresse que le routeur distribue comme serveur DNS, détenue par un seul Pi du site à la fois. |
| keepalived | Le programme qui déplace l'adresse partagée entre les Pi. |
| Failover | Le passage de l'adresse partagée à un autre Pi quand celui qui la détient tombe en panne. |
| nebula-sync | Un outil séparé qui copie les paramètres de Pi-hole d'un Pi vers les autres. |
| Gravity | La base des domaines bloqués de Pi-hole, reconstruite à partir des blocklists. |
| Teleporter | Le backup de configuration propre à Pi-hole. |
| Audit trail | L'enregistrement de tout ce qui a été fait sur un Pi, chaque entrée liée à la précédente. |
| Nom canary | Un nom que rien de légitime ne demande, donc toute query pour lui montre que quelqu'un fouille. |
| Quarantine | Un groupe Pi-hole où un appareil voit chaque nom bloqué sauf une courte allowlist. |
| Newly Registered Domains | Des domaines enregistrés ces dernières semaines, où vivent surtout le phishing et les malwares. |
| MITRE ATT&CK | Un catalogue public de techniques d'attaque, utilisé par les SIEM pour classer les constats. |
| SIEM | Un système qui collecte les événements de sécurité de nombreuses sources, comme Wazuh, Splunk ou Sentinel. |

## Licence et soutien {#licence}

DNS Pair Watch est © 2026 John Zeppos et publié sous licence MIT. Vous pouvez l'utiliser, le copier, le modifier et le partager, y compris commercialement, tant que la mention de droit d'auteur et la licence l'accompagnent. Il est fourni sans aucune garantie. Il a été écrit avec l'aide de l'IA selon la conception et sous la direction de John Zeppos.

Pi-hole est une marque déposée de Pi-hole LLC. Ce projet n'est ni affilié à Pi-hole LLC ni approuvé par elle. Si DNS Pair Watch vous est utile, pensez à soutenir aussi Pi-hole.

Questions, idées et rapports de bogues sont les bienvenus sur la [page du projet sur GitHub](https://github.com/JZep2025/DNS-Pair-Watch). Vous pouvez soutenir la suite du travail sur [buymeacoffee.com/jzeppos](https://buymeacoffee.com/jzeppos).
