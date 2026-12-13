# Guida, DNS Pair Watch

@ Per iniziare

## Che cos'è DNS Pair Watch {#what}

DNS Pair Watch è un pannello per chi usa Pi-hole su più di una macchina, perché il DNS continui a funzionare quando una di esse si guasta. La maggior parte usa una coppia a casa, un Pi principale e uno di riserva. Alcuni ne usano tre o più, o Pi in più luoghi, per esempio a casa e in ufficio. DNS Pair Watch gira su ognuno e li mostra uno accanto all'altro, così vedi a colpo d'occhio se ciascuno risponde, se bloccano tutti le stesse cose, quanto sono caldi e se ci sono aggiornamenti in attesa.

Si occupa anche del lavoro di routine, un Pi alla volta e solo mentre un altro Pi risponde al DNS: aggiornare le liste di blocco, aggiornare Pi-hole, installare gli aggiornamenti di sistema, riavviare, fare backup e copiarli altrove. E fornisce la prova che il tuo DNS è resiliente: una prova di failover che misura il passaggio, un rapporto mensile di disponibilità e un registro di audit che mostra chi ha fatto cosa.

È un progetto indipendente. Non è creato, approvato né supportato da Pi-hole LLC, e lavora accanto a Pi-hole senza cambiare nulla di Pi-hole.

### Come funziona

Ogni Pi ha la propria copia, e ogni copia misura solo sé stessa. La pagina che apri chiede le misure a ogni Pi e le mette insieme. Per questo puoi aprire il pannello da qualsiasi Pi, o dall'indirizzo condiviso, e vederli comunque tutti.

| Parte | Cosa fa |
|---|---|
| Misure | Ogni 2 minuti registra temperatura, una query di prova, limitazione, aggiornamenti in attesa, ventola, alimentazione e se il Pi detiene l'indirizzo condiviso. |
| Dettagli | Ogni 5 minuti registra hardware, versioni, server DNS, liste di blocco, stato dell'archiviazione, keepalived e nebula-sync, e prova tre servizi DNS pubblici (Quad9, Google e Cloudflare). |
| Server web | Serve la pagina e la cronologia sulla porta 8099, in IPv4 e IPv6. Gira come utente senza privilegi `nobody`. |
| Esecutori di attività | Piccoli servizi di sistema che eseguono le attività avviate dalla pagina, dopo che il server web ha verificato che puoi farlo. |
| Backup notturno | Un backup Teleporter della configurazione di Pi-hole alle 03:30, conservato sul Pi e copiato sulle destinazioni scelte. |

Il server web non esegue mai nulla da amministratore. Lascia una richiesta in una cartella, e un servizio di sistema avviato solo per quello la prende in carico. La parte rivolta alla rete resta così piccola e priva di poteri quanto possibile.

## Cosa ti serve {#need}

- Due o più macchine con Pi-hole versione 6, fino a otto. Un Raspberry Pi 4 o Pi 5 è ideale. Va bene anche qualsiasi macchina con Debian o Ubuntu, come un mini PC o una macchina virtuale. Funziona anche una sola macchina, ma allora nessuno può sostituirla.
- Pi-hole installato direttamente o in un container Docker. L'installer trova il container, oppure lo indichi con `DPW_PIHOLE_CONTAINER`.
- Un indirizzo fisso per ogni Pi, IPv4 o IPv6.
- Extra facoltativi che il pannello mostra quando li trova: un indirizzo condiviso con keepalived, nebula-sync per copiare le impostazioni tra i Pi, dnscrypt-proxy per il DNS cifrato, un SSD NVMe e una ventola. Una riga per qualcosa che non hai mostra un trattino.

Alcune misure esistono solo su certo hardware. Un Pi 5 misura la tensione in ingresso e l'assorbimento, un Pi 4 no. Le schede SD non hanno sensore di temperatura.

## Installare {#install}

Copia `install.sh` su ogni Pi ed eseguilo lì. Chiede gli indirizzi dei primi due Pi e l'indirizzo condiviso. Dai le stesse risposte e la stessa password admin su ogni Pi.

```
sudo DPW_PASSWORD='a-strong-password' bash install.sh
```

Puoi indicare tutto in anticipo, comodo per uno script o per una seconda esecuzione:

```
sudo DPW_PASSWORD='a-strong-password' \
     DPW_PI1_NAME='pi-hole' DPW_PI1_ROLE='Master' DPW_PI1_IP='192.168.1.10' \
     DPW_PI2_NAME='pi-backup' DPW_PI2_ROLE='Backup' DPW_PI2_IP='192.168.1.11' \
     DPW_SHARED_IP='192.168.1.12' bash install.sh
```

| Opzione | Significato |
|---|---|
| `DPW_ADMIN` | Il nome del primo admin, admin se non ne scegli un altro. |
| `DPW_PASSWORD` | La password di quell'admin, almeno 8 caratteri. Senza, la prima installazione la chiede. |
| `DPW_PI1_*`, `DPW_PI2_*` | Nome, ruolo e indirizzo del primo e del secondo Pi. Aggiungi altri Pi più tardi in Impostazioni. |
| `DPW_SHARED_IP` | L'indirizzo condiviso della prima sede, oppure omettilo se non lo usi. |
| `DPW_PORT` | La porta, 8099 se non ne scegli un'altra. |
| `DPW_HTTPS=1` | Parte con HTTPS attivo. |
| `DPW_CERT`, `DPW_KEY` | Il tuo certificato e la sua chiave, al posto di quelli creati dal Pi. |
| `DPW_FAILOVER=1` | Configura anche il failover con keepalived, vedi [Failover con keepalived](#failover). |
| `DPW_FAILOVER_REPLACE=1` | Sostituisce una configurazione keepalived fatta da te. Ne viene conservata una copia. |
| `DPW_LOG2RAM=1` | Tiene i log di sistema in memoria per risparmiare la scheda SD. Serve poi un riavvio. |
| `DPW_PIHOLE_CONTAINER` | Il container Docker in cui gira Pi-hole, quando l'installer non deve cercarlo. |
| `DPW_PIN` | Il PIN condiviso della versione 22 e precedenti, ancora accettato come password admin. |

Alla fine l'installer mostra l'indirizzo del pannello, per esempio `http://192.168.1.10:8099`. Eseguirlo di nuovo mantiene impostazioni, utenti, registro di audit, cronologia e backup.

### Più di due Pi, e più di un luogo

Installa DNS Pair Watch su ogni Pi con la stessa password admin. Poi apri **Impostazioni**, premi **Aggiungi un Pi** per ogni Pi in più, indica indirizzo e sede, e salva su ogni Pi. Esci e accedi di nuovo, così hai accesso anche ai nuovi Pi, e salva ancora una volta perché ricevano le stesse impostazioni.

Una sede è un luogo i cui Pi servono gli stessi dispositivi, di solito una casa o un ufficio. I Pi della stessa sede si sostituiscono a vicenda: un'attività che interrompe il DNS su uno di essi parte solo mentre un altro Pi di quella sede risponde. Ogni sede può avere il proprio indirizzo condiviso.

## Primi passi dopo l'installazione {#first}

1. Apri il pannello e premi **Accedi** nel menu a sinistra. Dopo un aggiornamento dalla versione 22 o precedenti, accedi come admin con il vecchio PIN e scegli una password.
2. Apri **Impostazioni**, controlla nomi, ruoli, indirizzi e sedi, e salva su ogni Pi.
3. In **Il mio account**, attiva l'accesso a due fattori.
4. Se usi HTTPS, rendi attendibile una volta l'autorità di certificazione di ogni Pi su ogni dispositivo, vedi [HTTPS](#https).
5. In **Avvisi**, configura almeno un canale e invia una prova.
6. In **Backup**, aggiungi una destinazione che non sia il disco del Pi.
7. Su ogni Pi, esegui l'autocontrollo: `sudo dnspairwatch-doctor`. Dovrebbe terminare senza nulla di guasto.

@ Uso quotidiano

## Leggere il pannello {#read}

### Il menu a sinistra

In alto: il nome, la versione e la sua data, poi ogni Pi con il tempo di attività, se le liste sono allineate e quando nebula-sync è stato eseguito l'ultima volta. Sotto, le funzioni, la lingua e il tema colori. Su un telefono il menu si chiude nel pulsante **Menu**.

### Il riquadro in alto

**Serve la rete** mostra, per ogni sede, quale Pi detiene l'indirizzo condiviso. Avvisa quando più Pi lo rivendicano o quando nessuno lo detiene. **Impostazioni su ogni Pi** confronta liste di blocco, regole di consenso e blocco, gruppi, record DNS locali e server DNS di tutti i Pi. Quando differiscono, **mostra cosa** elenca ogni voce che solo alcuni Pi hanno. **Strumento di sincronizzazione** mostra quando nebula-sync ha copiato le impostazioni l'ultima volta.

### Le schede

Ogni Pi ha una scheda, e tutte le schede mostrano le stesse righe nello stesso ordine, così puoi leggere da una all'altra. Con più di una sede, le schede sono raggruppate sotto il nome della loro sede. Il punto accanto al nome è verde quando il DNS risponde, rosso quando non risponde e grigio quando il Pi non è raggiungibile o non invia nulla da 5 minuti.

| Sezione | Cosa vedi |
|---|---|
| Stato | Se il DNS risponde, e la quota di controlli superati nel periodo § L'ultima prova di failover e lo stato di keepalived § Tempo di risoluzione, tempo di attività e ultima misura |
| Aggiornamenti | Versioni di Pi-hole e aggiornamenti in attesa § nebula-sync, pacchetti di sistema e container Docker § La finestra di manutenzione, l'ultima attività e i pulsanti delle attività |
| Temperature, Alimentazione e raffreddamento | Temperatura di processore e SSD, limitazione § Ventola, tensione in ingresso e assorbimento su un Pi 5, energia consumata |
| Rete, Server DNS | Collegamento Ethernet e fonte di alimentazione § Dove Pi-hole invia le sue domande § dnscrypt-proxy con ogni server cifrato, il suo tempo di risposta e il più veloce |
| Liste di blocco, Query | Domini bloccati e ultimo aggiornamento di gravity § Query e quota bloccata nel periodo, contate in tempo reale ogni 15 secondi § Domini più bloccati e dispositivi più attivi |
| Stato dell'archiviazione, Backup | Scritture ed errori della scheda SD, usura ed errori dell'SSD § L'ultimo backup della configurazione, dove è stato copiato, Scarica ed Esegui backup ora |
| Hardware, Periferiche | Modello, scheda, processore, memoria, firmware, archiviazione e sistema operativo § Dispositivi USB e PCIe, HAT, schermi, fotocamere, Wi-Fi, Bluetooth e porte di rete |

### Sul telefono

Su uno schermo stretto la pagina inizia con una riga per Pi: il punto, se il DNS risponde, la temperatura e se ci sono aggiornamenti in attesa. Tocca una riga per andare alla sua scheda. Le sezioni delle schede sono chiuse sotto i loro titoli, tocca un titolo per aprirlo o chiuderlo. La pagina ricorda quali sezioni hai aperto. I pulsanti del periodo stanno su una riga che scorre di lato.

### Grafici

Scegli un periodo in alto, da 6 ore a un anno, oppure le tue date. I periodi oltre 8 giorni mostrano medie orarie, e il valore più alto in ogni legenda resta il vero picco. Passa il puntatore su un grafico per leggere i valori esatti.

- **Query nel tempo** mostra le query di tutti i Pi insieme all'ora, o al giorno per i periodi lunghi, con la parte bloccata.
- **Temperatura** mostra ogni Pi con le linee di avviso e di allarme.
- **Risposte DNS** mostra una striscia verde, rossa o grigia per Pi. Grigio significa nessun dato, di solito perché il Pi era spento o si riavviava.
- **Tempo di risoluzione** mostra, per ogni Pi, quanto impiega a risolvere un nome mai visto.
- **Servizi DNS pubblici** mostra Quad9, Google e Cloudflare provati dalla tua linea, cifrati e sulla normale porta 53. I segni rossi in basso sono prove senza risposta. Quando le prove cifrate rispondono e quelle sulla porta 53 falliscono, qualcosa sulla linea blocca il DNS ordinario.

### Dispositivi rumorosi, eventi e icona della scheda

**Dispositivi rumorosi in questo periodo** elenca ogni dispositivo che chiede lo stesso nome bloccato centinaia di volte al giorno, e ogni dispositivo che cerca per nome ogni indirizzo della tua rete, come fa uno scanner di rete. Ogni riga dice cosa lo causa di solito e cosa fare. Fai clic su un dispositivo per vedere i nomi che chiede di più.

La tabella in basso elenca interruzioni, vuoti, riavvii e failover nel periodo. La scheda del browser mostra un punto per Pi nei colori delle schede, e il suo titolo conta i Pi che richiedono attenzione.

## Le attività e le loro protezioni {#tasks}

Ogni attività che può interrompere il DNS parte solo se un altro Pi della stessa sede risponde al DNS, e in una sede gira una sola attività alla volta. I Pi che subentrano sono presi dalle impostazioni sul Pi stesso, così una pagina web non può deviare il controllo. Operatori e admin possono avviare attività, i lettori no.

| Pulsante | Cosa succede | Protezioni |
|---|---|---|
| Aggiorna | Una nuova misura di quel Pi. | Nessun accesso necessario § Al massimo ogni 15 secondi |
| Aggiorna gravity ora | Scarica di nuovo le liste di blocco. Il DNS continua a funzionare. | Non entro 5 minuti dall'ultimo aggiornamento § Non mentre gira un'altra attività |
| Aggiorna Pi-hole | Esegue `pihole -up`. Il DNS di quel Pi si ferma per un paio di minuti. | Un altro Pi della sede risponde al DNS § Ricontrolla il DNS dopo |
| Cerca aggiornamenti | Aggiorna gli elenchi dei pacchetti, non installa nulla. | Stessi controlli |
| Installa aggiornamenti di sistema | Un aggiornamento completo che mantiene i tuoi file di configurazione. | Un altro Pi della sede risponde al DNS § Dice quando serve un riavvio |
| Aggiorna il firmware di avvio | Su un Pi 4 o Pi 5, scrive un firmware di avvio più recente durante un riavvio. Visibile solo se c'è un aggiornamento. | Un altro Pi della sede risponde al DNS § Non togliere corrente durante il riavvio |
| Aggiorna i container | Scarica immagini più recenti per ogni container Docker Compose e riavvia quelli cambiati. | Un altro Pi della sede risponde al DNS § Ricontrolla il DNS dopo |
| Sincronizza ora | Sul Pi che esegue nebula-sync, copia subito impostazioni, liste e record DNS locali sugli altri Pi. | Attende che nebula-sync segnali il successo § Controlla poi che ogni altro Pi della sede risponda |
| Prova di failover | Sul Pi che detiene l'indirizzo condiviso, misura il passaggio, vedi [Dimostrare la resilienza](#proof). | keepalived viene sempre ripreso |
| Aggiorna il pannello | Installa l'ultima versione di DNS Pair Watch da GitHub, mantenendo tutto ciò che hai impostato. | Installa solo una versione firmata con la chiave di rilascio § Il DNS non ne risente |
| Server proxy, Applica | Sceglie quali server cifrati può usare dnscrypt-proxy. | Rimette l'elenco precedente se poi il DNS non risponde |
| Riavvia | Riavvia il Pi. Resta fuori rete per circa un minuto. | Un altro Pi della sede risponde al DNS |
| Esegui backup ora, Scarica | Fa un backup Teleporter, o ne scarica uno degli ultimi 14. | I backup sono leggibili solo dal pannello |

Aggiorna un Pi, aspetta che la sua scheda mostri completato, e solo allora aggiorna il successivo. La pagina rifiuta una seconda attività mentre una è in corso. Un Pi da solo nella sua sede può comunque fare backup e aggiornare il pannello, ma le attività che interrompono il DNS aspettano che abbia un compagno. Il pulsante **Pi-hole** di ogni scheda apre l'interfaccia web di Pi-hole di quel Pi. **Terminale** apre il terminale del tuo computer con `ssh` verso quel Pi, con l'utente SSH delle impostazioni.

## Cercare, consentire e bloccare un nome {#lookup}

In **Cerca un nome**, scrivi un nome come example.com e premi **Cerca**. Ogni Pi risponde allora per sé: se blocca il nome o lo risolve, in quanto tempo, e quali delle sue liste di blocco, liste di consenso e regole proprie contengono il nome, regole regex comprese. Una differenza tra i Pi si vede subito, per esempio quando solo uno di loro ha una regola.

Un operatore o un admin vede dei pulsanti sotto la risposta. **Consenti su ogni Pi** e **Blocca su ogni Pi** aggiungono il nome con i comandi propri di Pi-hole, `pihole allow` e `pihole deny`, su ogni Pi. Quando un Pi ha già una tale regola, un pulsante la rimuove di nuovo su ogni Pi. Pi-hole ricarica le sue liste senza fermare il DNS, quindi funziona anche su un Pi da solo nella sua sede, e ogni modifica è nel registro di audit. In **Dispositivi rumorosi**, **cerca** accanto a un nome bloccato inserisce il nome per te.

## Lingua e colori {#language}

Il pannello e questa guida sono in inglese, tedesco, francese, italiano e spagnolo. Scegli la lingua in fondo al menu, e ogni browser ricorda la sua scelta. La prima volta la pagina segue la lingua del tuo browser. Date, numeri e durate seguono la lingua. Nomi, domini e indirizzi che arrivano dai Pi restano come sono. Chiaro, Scuro o Sistema imposta i colori.

@ Amministrazione

## Impostazioni {#settings}

Apri **Impostazioni** nel menu. Il salvataggio richiede un admin. Ogni Pi tiene la propria copia delle impostazioni, quindi salva su ogni Pi.

| Impostazione | A cosa serve |
|---|---|
| Nome | Come si chiama il Pi sulla sua scheda e nei grafici. |
| Ruolo | Un'etichetta breve come Master o Backup, usata in legende, pulsanti e tabella degli eventi. |
| Indirizzo | L'indirizzo IPv4 o IPv6 fisso del Pi. Gli indirizzi IPv6 si scrivono come al solito, per esempio `fd00::10`. |
| Utente SSH | L'utente per il pulsante Terminale, per esempio `pi`. |
| Sede | Il luogo a cui appartiene il Pi. I Pi della stessa sede si sostituiscono a vicenda. |
| Indirizzo condiviso | Uno per sede: l'indirizzo keepalived che il router distribuisce come server DNS e che passa a un altro Pi della sede quando uno si guasta. Lascialo vuoto se non lo usi. |
| Temperature di avviso e di allarme | Dalla temperatura di avviso i valori appaiono in rosso. L'allarme è una linea sul grafico e la soglia degli avvisi. Un Pi si limita a 80 °C. |
| Porta e HTTPS | Dove ascolta il pannello e se cifra. Cambiarli riavvia il pannello, e la pagina passa al nuovo indirizzo. |
| Tutti devono accedere | Nasconde il pannello a chiunque non abbia effettuato l'accesso. |

**Aggiungi un Pi** aggiunge un Pi, fino a otto, e **Rimuovi questo Pi** ne rimuove uno. Un nuovo nome di sede riceve subito il proprio campo per l'indirizzo condiviso.

## Utenti, ruoli e accesso a due fattori {#users}

Chi cambia qualcosa accede con il proprio nome, così il registro di audit mostra chi ha fatto cosa. **Accedi** ti collega a ogni Pi per 12 ore. La sessione resta in questo browser e viene inviata con ogni richiesta, mai come cookie, così nessun altro sito può agire a tuo nome.

| Ruolo | Può |
|---|---|
| lettore | Vedere il pannello |
| operatore | Tutto ciò che può un lettore § Eseguire attività, riavviare un Pi, sincronizzare, fare e scaricare backup |
| admin | Tutto ciò che può un operatore § Cambiare impostazioni e certificati § Gestire utenti, avvisi, backup, manutenzione e integrazioni § Leggere ed esportare il registro di audit |

Un admin gestisce gli utenti in **Utenti**. Ogni modifica viene salvata su ogni Pi. C'è sempre almeno un admin, e nessuno può rimuovere sé stesso. Le password hanno almeno 8 caratteri e sono conservate solo come hash PBKDF2 con sale. Cinque password errate bloccano quell'utente per 15 minuti, e dieci da un indirizzo bloccano quell'indirizzo. Un admin può togliere un blocco in **Utenti**.

### Accesso a due fattori

In **Il mio account** chiunque può aggiungere alla password un codice da un'app di autenticazione: Microsoft Authenticator, Google Authenticator, 1Password e qualsiasi app che mostri codici a sei cifre. Premi **Configura l'accesso a due fattori**, poi in Microsoft Authenticator scegli **Aggiungi account**, **Altro account** e scansiona il codice, oppure scegli **Immetti codice manualmente** e digita la chiave. Inserisci il codice mostrato dall'app per attivarlo.

La pagina mostra poi otto codici di recupero, una sola volta. Conservali al sicuro: ognuno ti fa accedere una volta al posto di un codice se perdi il telefono. Un codice dell'app vale una volta e per circa un minuto, quindi gli orologi dei Pi devono essere giusti. Un admin può disattivare l'accesso a due fattori di qualcuno in **Utenti**.

### Password dimenticata o accesso bloccato

Sul Pi, imposta una nuova password admin e togli ogni blocco, poi fai lo stesso sugli altri Pi:

```
sudo DPW_PASSWORD='a-new-password' python3 /usr/local/lib/dnspairwatch/dpw_sec.py set-user admin admin
sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py unlock
sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py mfa-off admin
```

## Avvisi {#alerts}

Un admin imposta gli avvisi in **Avvisi** e li salva su ogni Pi. Ogni Pi controlla una volta al minuto se il DNS risponde su sé stesso e su ogni altro Pi, se supera la linea di allarme, se l'indirizzo condiviso è passato a lui, se nebula-sync è fallito, se l'archiviazione segnala usura o errori, se una finestra di manutenzione è fallita e se un certificato scade entro tre settimane. Poiché ogni Pi controlla gli altri, un avviso arriva anche quando un Pi è del tutto spento, e lo invia un solo Pi: il primo dell'elenco che risponde ancora.

Un problema riceve un messaggio, un promemoria ogni poche ore finché dura, e un messaggio di ritorno alla normalità quando finisce. Una pausa e un limite orario evitano che un'ora storta inondi il tuo telefono. **Invia un test** verifica i canali salvati.

Altre due opzioni: un avviso quando le liste di blocco di Pi-hole non sono state aggiornate da oltre una settimana, il che di solito significa che il suo aggiornamento settimanale fallisce, e un riepilogo ogni lunedì mattina in cui ogni Pi dice com'è andata la sua settimana: DNS risposto, query e quota bloccata, il momento più caldo, gli aggiornamenti in attesa, il suo ultimo backup, il suo registro di audit e se gli altri Pi rispondono.

| Canale | Come configurarlo |
|---|---|
| ntfy | Installa l'app ntfy e iscriviti a un argomento difficile da indovinare § Inserisci qui lo stesso argomento, il server resta https://ntfy.sh se non hai il tuo |
| Telegram | Scrivi a @BotFather, invia /newbot e copia il token § Invia un messaggio al tuo bot, apri https://api.telegram.org/bot<token>/getUpdates e copia l'ID della chat |
| Email | Qualsiasi casella che permette SMTP, per esempio smtp.office365.com, porta 587 con STARTTLS § Molti provider chiedono una password per le app |
| WhatsApp | Usa CallMeBot, un gateway gratuito per uso personale § Aggiungi +34 644 66 32 62 ai contatti e invia: I allow callmebot to send me messages § Inserisci la chiave API della risposta e il tuo numero con prefisso internazionale |

Token, password e chiavi restano sui Pi e appaiono come asterischi nella pagina. Ogni avviso inviato, e ogni invio fallito, è nel registro di audit.

## Backup in più luoghi {#backups}

Ogni Pi conserva i suoi ultimi 14 backup della configurazione sul proprio disco. Quella copia muore con il disco, per questo un admin può aggiungere fino a sei destinazioni in **Backup**. Ogni backup, quello notturno ed **Esegui backup ora**, viene copiato su ogni destinazione attiva, e ogni copia viene verificata all'arrivo. **Prova** invia un piccolo file, lo verifica e lo rimuove. Ogni destinazione conserva le copie più recenti di ogni Pi, 30 se non scegli diversamente, così tutti i Pi possono condividere una cartella.

| Destinazione | Come configurarla |
|---|---|
| Condivisione NAS (SMB) | Crea sul NAS una cartella condivisa e un utente che possa scriverci § Inserisci indirizzo del NAS, condivisione, cartella, utente e password |
| Altra macchina (rsync via ssh) | Salva la destinazione una volta, poi riapri Backup: mostra la chiave di ogni Pi § Aggiungi quella riga a `~/.ssh/authorized_keys` dell'utente su quella macchina, poi premi Prova |
| Cloud (rclone) | Sul Pi: `sudo apt install rclone`, poi `sudo rclone config` e crea un remote § Per SharePoint o OneDrive scegli onedrive, rispondi No alla configurazione automatica, esegui `rclone authorize "onedrive"` sul tuo computer e incolla il risultato § Google Drive, Dropbox, S3, Backblaze e molti altri funzionano allo stesso modo |
| Una cartella su questo Pi | Una chiavetta USB o un secondo disco sotto /mnt o /media § Protegge da un file danneggiato, non dalla perdita del Pi |

Spunta **Cifra prima che lasci il Pi** per ogni destinazione che non controlli del tutto. La copia viene cifrata con AES 256 e la tua passphrase, e solo quella passphrase la apre:

```
openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -in backup.zip.enc -out backup.zip
```

Conserva la passphrase in un posto diverso dai Pi.

## Finestra di manutenzione {#maint}

In **Manutenzione** un admin sceglie un giorno, un'ora e quali aggiornamenti eseguire: aggiornamenti di sistema, Pi-hole, container Docker, firmware di avvio e DNS Pair Watch stesso. Ogni esecuzione inizia con un backup della configurazione e finisce con un riavvio quando gli aggiornamenti lo richiedono.

In ogni sede i Pi procedono uno dopo l'altro. Prima i Pi che non servono la rete, per ultimo quello che detiene l'indirizzo condiviso. Ogni Pi successivo inizia dopo l'attesa impostata, 45 minuti di base, e solo quando ogni Pi prima di lui ha finito in buona salute e risponde al DNS. Altrimenti salta questa finestra, e un avviso spiega perché. Un passaggio fallito ferma l'esecuzione di quel Pi. Le sedi non si aspettano tra loro. Ogni scheda mostra com'è andata la sua ultima finestra, e ogni passaggio è nel registro di audit.

## Cronologia impostazioni {#history}

Ogni modifica salvata in Impostazioni, Avvisi, Backup, Manutenzione e Integrazioni conserva una versione, le ultime 60 su ogni Pi. In **Cronologia impostazioni** vedi chi ha cambiato cosa e quando, confronti qualsiasi versione con ora e la ripristini. Il ripristino conserva prima le impostazioni attuali come versione, così puoi sempre tornare indietro. **Esporta le impostazioni** le scarica come file, e **Importa un file** applica un tale file a ogni Pi, il modo più rapido anche per configurare nuovi Pi allo stesso modo. Password, token e chiavi non lasciano mai i Pi: un file esportato ha asterischi al loro posto, e un ripristino o un'importazione mantiene quelli impostati ora. Gli utenti non ne fanno parte.

@ Resilienza e prove

## Failover con keepalived {#failover}

Con un indirizzo condiviso, il router distribuisce un solo indirizzo DNS, e keepalived lo sposta su un altro Pi quando quello che lo detiene si guasta. DNS Pair Watch può configurarlo per te. Esegui l'installer con `DPW_FAILOVER=1` su ogni Pi della sede:

```
sudo DPW_FAILOVER=1 DPW_PASSWORD='...' bash install.sh
```

Installa keepalived e scrive `/etc/keepalived/keepalived.conf` dalle impostazioni. Il primo Pi della sede nelle impostazioni è quello principale. Gli altri sono di riserva, nell'ordine dell'elenco. I Pi si parlano direttamente, senza multicast. Ogni pochi secondi keepalived esegue un controllo che considera sano un Pi solo mentre `pihole-FTL` gira e risponde a una domanda DNS. Così un Pi il cui DNS si è fermato cede l'indirizzo anche se il Pi stesso funziona ancora. Il Pi principale riprende l'indirizzo 60 secondi dopo essere tornato sano, così non oscilla.

> La sicurezza viene prima, perché un errore lascia tutta la casa senza DNS. La configurazione si rifiuta quando l'indirizzo condiviso risponde già sulla rete e non è uno dei tuoi Pi. Non sovrascrive mai una configurazione keepalived che non ha scritto, a meno che tu imposti `DPW_FAILOVER_REPLACE=1`, e in quel caso ne tiene una copia accanto. Provala sui tuoi Pi, poi esegui una prova di failover.

La riga **keepalived** di ogni scheda mostra se il Pi detiene l'indirizzo condiviso, è in attesa o in guasto, e se keepalived è stato configurato da DNS Pair Watch o da te. `install.sh --uninstall` rimuove una configurazione che ha scritto, rimette quella che avevi prima e lascia intatta una configurazione che non ha creato. Per vedere cosa farebbe la configurazione senza cambiare nulla:

```
sudo python3 /usr/local/lib/dnspairwatch/dpw_failover.py check
```

Il failover DHCP non ne fa parte. nebula-sync copia le impostazioni di Pi-hole tra i Pi.

## Dimostrare la resilienza {#proof}

### Prova di failover

Sul Pi che detiene l'indirizzo condiviso, **Prova di failover** mette in pausa keepalived lì e misura quanto impiega un altro Pi a rispondere al DNS sull'indirizzo condiviso. Attende cinque secondi per confermare che il DNS regge, riprende keepalived e misura il ritorno. keepalived viene sempre ripreso, qualunque cosa accada. La scheda mostra l'ultima prova. Eseguila una volta al mese: trasforma «dovrebbe passare all'altro» in un risultato misurato.

### Rapporto di disponibilità

In **Rapporto** un admin sceglie un mese e vede, o scarica in PDF, la disponibilità DNS, ogni interruzione con la sua durata, il tempo medio di ripristino, ogni spostamento di un indirizzo condiviso, ogni prova di failover e ogni attività di manutenzione e modifica da tutti i registri di audit. Una sede conta come disponibile in un intervallo di 2 minuti quando almeno uno dei suoi Pi ha risposto al controllo DNS. Con più sedi, il servizio conta come disponibile solo quando ogni sede che ha riferito era disponibile, e il rapporto mostra anche ogni sede. Un'impronta SHA-256 dei dati viene scritta nel registro di audit quando si crea il PDF, così una copia si può verificare in seguito. Per un rapporto completo ogni Pi deve essere raggiungibile e devi aver effettuato l'accesso su ciascuno.

### Monitoraggio e SIEM

Ogni Pi serve metriche Prometheus su `/metrics`: DNS attivo, tempo di risoluzione, temperatura, indirizzo condiviso, query delle ultime 24 ore, backup, nebula-sync e integrità del registro di audit. In **Integrazioni** un admin crea un token per le metriche, che Prometheus invia come token Bearer. Lì ogni voce di audit può anche andare via syslog (RFC 5424, UDP o TCP) a Wazuh, Splunk, Graylog o un altro SIEM, il che conserva anche una copia del registro di audit fuori dai Pi.

Per un servizio di monitoraggio come Uptime Kuma, `/api/health` risponde 200 finché il Pi risponde al DNS e la sua ultima lettura ha meno di dieci minuti, altrimenti 503. Non chiede l'accesso e non dice altro.

## Il registro di audit {#audit}

Ogni Pi registra ogni accesso, accesso fallito e blocco, ogni attività con chi l'ha richiesta e come è finita, ogni modifica di impostazioni, utenti e certificati, ogni download di backup e ogni aggiornamento. Ogni voce porta l'hash della precedente, così modificare, rimuovere o inserire una voce interrompe la catena da quel punto. **Registro di audit** mostra le voci più recenti con l'esito di quel controllo, ed esporta l'intero registro in CSV o righe JSON. Conserva esportazioni regolari altrove: chi ha pieni diritti su un Pi potrebbe riscriverne la catena, ma non le copie che già possiedi.

Quando il registro di un Pi supera 10 MB, viene compresso in un archivio sigillato accanto e la catena prosegue in un file nuovo. L'impronta di ogni archivio e l'ultimo anello della catena sono conservati in `anchor.json`, così il controllo si accorge di un archivio modificato o rimosso. Le esportazioni e il rapporto PDF leggono ancora gli archivi, e `sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py verify --full` controlla anche ogni archivio riga per riga.

@ Sicurezza

## HTTPS e l'autorità di certificazione privata {#https}

Senza HTTPS il pannello e la tua password viaggiano in chiaro nella rete. In una rete privata di cui ti fidi è accettabile, e HTTPS è meglio non appena altre persone o dispositivi ospiti la condividono.

Spunta **Usa HTTPS** in Impostazioni e salva su ogni Pi. Ogni Pi crea allora la propria piccola autorità di certificazione e firma un certificato per i propri indirizzi e per l'indirizzo condiviso della sua sede. L'autorità può garantire solo indirizzi delle tue reti domestiche e i nomi propri di quel Pi, così nemmeno chi la rubasse potrebbe falsificare un altro sito. Il Pi rinnova il certificato un mese prima della scadenza, e i dispositivi che si fidano dell'autorità accettano il nuovo senza avvisi.

### Rendere attendibile ogni Pi una volta

Apri ogni Pi una volta in HTTPS e accetta l'avviso. Poi in Impostazioni usa **Scarica l'autorità di certificazione** per ogni Pi e rendi attendibile quel file su ogni dispositivo. Controlla che l'impronta SHA-256 mostrata corrisponda a quella del tuo dispositivo.

| Dispositivo | Passaggi |
|---|---|
| Mac | Fai doppio clic sul file, Accesso Portachiavi lo aggiunge § Fai doppio clic su DNS Pair Watch CA, apri Fidati, imposta Quando si utilizza questo certificato su Fidati sempre § Chiudi il browser e riapri il pannello |
| iPhone o iPad | Apri il link in Safari e consenti il download § Impostazioni, Generali, VPN e gestione dispositivi, installa il profilo § Impostazioni, Generali, Info, Impostazioni certificati, attiva l'attendibilità completa |
| Windows | Fai doppio clic sul file, Installa certificato, Utente corrente § Mettilo in Autorità di certificazione radice attendibili § Riavvia il browser |

Dopo aver cambiato l'indirizzo di un Pi, premi **Crea nuovi certificati**. Un indirizzo nella stessa rete domestica mantiene la stessa autorità. Un certificato nomina solo indirizzi che la sua autorità può garantire. Per coprire indirizzi IPv6 con un'autorità creata prima della versione 30, rimuovi `/var/lib/dnspairwatch/tls/ca.pem` e `ca.key` su quel Pi, premi **Crea nuovi certificati** e rendi attendibile la nuova autorità ancora una volta.

Per usare un tuo certificato, installalo con `DPW_CERT` e `DPW_KEY`. Un Pi che non riesce a caricare il certificato torna al semplice HTTP, così puoi sempre raggiungerlo.

## Versioni firmate {#signed}

Ogni versione porta una firma, `install.sh.sig`, fatta con la chiave di rilascio di DNS Pair Watch. Ogni Pi conserva la metà pubblica di questa chiave, e **Aggiorna il pannello** e la finestra di manutenzione installano un download solo se la firma corrisponde. Per verificare a mano un installer scaricato:

```
echo 'dpw-release namespaces="dpw-release" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICSRm37IbHMNzboOloPXCrnoA+6EruNUqrazcMBeDTli' > allowed_signers
ssh-keygen -Y verify -f allowed_signers -I dpw-release -n dpw-release -s install.sh.sig < install.sh
```

La risposta deve essere Good "dpw-release" signature. L'impronta della chiave è `SHA256:qLHP0tzHUo9A3j5nvlLgevMJFpdRrHdGDVdZV3z0D3s`.

## Vederlo fuori casa {#remote}

Non aprire mai la porta del pannello verso Internet sul router. Usa invece un collegamento di rete privato. Tailscale funziona bene: installalo su un Pi, annuncia la rete di casa come route di sottorete, approvala e installa Tailscale sul portatile o sul telefono. Una VPN WireGuard sul router fa lo stesso. Anche i Pi in sedi diverse hanno bisogno di un tale collegamento tra loro, per vedersi e controllarsi.

Per aprire il pannello come app: in Safari su Mac **File**, **Aggiungi al Dock**, in Chrome **Trasmetti, salva e condividi**, **Crea scorciatoia**, **Apri come finestra**, in Edge **App**, **Installa questo sito come app**, e su iPhone **Condividi**, **Aggiungi alla schermata Home**.

## I tuoi dati {#data}

- Tutto resta sui tuoi Pi, in `/var/lib/dnspairwatch`. Nulla viene inviato all'autore o ad altri servizi.
- Le misure sono conservate circa 13 mesi, meno di 20 MB per Pi.
- I conteggi delle query vengono letti dal database di Pi-hole senza modificarlo. Il servizio web può leggere quel solo file e nient'altro di Pi-hole.
- L'unico traffico che i Pi creano fuori dalla tua rete è una query di prova ogni 2 minuti e le prove di tre servizi DNS pubblici ogni 5 minuti. Contattano GitHub solo quando aggiorni il pannello.
- Il browser chiede a GitHub, una volta per caricamento della pagina, se esiste una versione più recente, senza alcuna informazione su di te o sui tuoi Pi.

@ Riferimento

## L'autocontrollo {#doctor}

Su qualsiasi Pi, esegui:

```
sudo dnspairwatch-doctor
```

Passa in rassegna tutto ciò di cui DNS Pair Watch ha bisogno e dice per ogni controllo ok, WARN o FAIL, con cosa fare. Controlla le impostazioni e se questo Pi vi compare, Pi-hole e il DNS locale, i servizi del pannello, che il pannello risponda in IPv4 e IPv6, misure e dettagli, l'accesso al database delle query, l'orologio, il certificato, la chiave di rilascio, gli admin e il registro di audit, lo spazio su disco, DNS e versione di ogni altro Pi, keepalived, nebula-sync e le copie di backup. Non cambia nulla. `--json` dà lo stesso per uno script, e il codice di uscita è 1 quando qualcosa è guasto. Eseguilo dopo l'installazione, dopo un aggiornamento e ogni volta che qualcosa non torna.

## Risoluzione dei problemi {#trouble}

### Una scheda dice che un Pi non è raggiungibile

Controlla che il Pi sia acceso e che il suo indirizzo in Impostazioni sia giusto. In HTTPS, apri il link sulla scheda e accetta il certificato. Sul Pi, `sudo dnspairwatch-doctor` mostra cosa non va.

### Un'attività dice che nessun altro Pi di questa sede risponde

Le attività che interrompono il DNS hanno bisogno di un altro Pi della stessa sede che risponda al DNS. Controlla che l'altro Pi sia acceso e che entrambi abbiano la stessa sede in Impostazioni.

### I Pi mostrano impostazioni o versioni diverse

Esegui lo stesso installer su ogni Pi, poi salva le impostazioni su ogni Pi da una sola pagina.

### Le misure sono vecchie o mancano

`sudo /usr/local/bin/dnspairwatch-collect` prende una misura a mano e mostra ogni errore.

### I codici a due fattori vengono rifiutati

L'orologio del Pi è probabilmente sbagliato. `timedatectl` lo mostra, e `sudo timedatectl set-ntp true` attiva la sincronizzazione dell'ora.

### Chrome non apre il pannello

Scrivi l'indirizzo completo con `https://`. Con HTTPS i Pi non rispondono più in semplice HTTP.

### Un indirizzo IPv6 non si apre

Scrivilo tra parentesi quadre nel browser, per esempio `http://[fd00::10]:8099`. Un indirizzo link-local, che inizia con fe80, non si può usare.

## Aggiornare e rimuovere {#update}

Per aggiornare, premi **Aggiorna il pannello** su ogni scheda quando esce una nuova versione, oppure esegui il nuovo `install.sh` su ogni Pi, uno dopo l'altro. Tutto ciò che hai impostato resta. Per rimuoverlo, esegui `sudo bash install.sh --uninstall`. Rimuove i servizi e i programmi, e una configurazione keepalived che ha creato. Cronologia e backup restano in `/var/lib/dnspairwatch` finché non elimini quella cartella.

## Sostituire un Pi {#replace}

Quando un Pi si guasta o la sua scheda SD o il suo SSD cede, gli altri Pi del suo sito continuano a rispondere al DNS e il cruscotto lo mostra fuori servizio. Per mettere un sostituto al suo posto:

1. Installa Raspberry Pi OS sul nuovo hardware e dagli l'indirizzo del vecchio Pi, con una prenotazione nel router o un indirizzo fisso. Se riceve un indirizzo nuovo, cambialo poi nelle **Impostazioni** degli altri Pi.
2. Installa Pi-hole. Se nebula-sync gira sul Pi principale, porta liste, regole e impostazioni al suo prossimo passaggio. Altrimenti ripristina l'ultimo backup Teleporter, che si trova in `/var/lib/dnspairwatch/backups` sugli altri Pi e in ogni posto elencato sotto **Backup**.
3. Esegui l'installatore con le stesse risposte e la stessa password admin degli altri Pi. Utenti e accesso a due fattori sono tenuti su ogni Pi, quindi ricreali sotto **Utenti**, oppure copia `/var/lib/dnspairwatch/auth/users.json` da un altro Pi.
4. Se HTTPS è attivo, il nuovo Pi ha creato una nuova autorità di certificazione. Rendila attendibile sui tuoi dispositivi, vedi [HTTPS](#https), e su ogni altro Pi esegui `sudo rm /var/lib/dnspairwatch/conf/peer_ca*.pem` perché imparino la nuova alla lettura successiva.
5. Se keepalived è stato configurato da DNS Pair Watch, esegui l'installatore con `DPW_FAILOVER=1` perché il nuovo Pi riprenda il suo posto nell'ordine.
6. Esegui `sudo dnspairwatch-doctor` su ogni Pi del sito, poi la **Prova di failover**.

La cronologia del vecchio Pi si perde con la sua scheda, a meno che tu non abbia una copia di `/var/lib/dnspairwatch`. Lo stesso vale per il suo registro di audit, a meno che non andasse a un SIEM via syslog, ed è un buon motivo per attivare syslog.

## Riferimento dei comandi {#commands}

| Comando | Cosa fa |
|---|---|
| `sudo dnspairwatch-doctor` | L'autocontrollo |
| `sudo bash install.sh` | Installa o aggiorna |
| `sudo bash install.sh --uninstall` | Rimuove DNS Pair Watch |
| `sudo /usr/local/bin/dnspairwatch-collect` | Prende una misura ora |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_failover.py check` | Mostra cosa farebbe la configurazione del failover |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py verify --full` | Controlla tutto il registro di audit, archivi compresi |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py unlock` | Toglie ogni blocco di accesso |
| `systemctl status dnspairwatch-web` | Mostra se il pannello è in esecuzione |

## Glossario {#glossary}

| Parola | Significato |
|---|---|
| Sede | Un luogo i cui Pi servono gli stessi dispositivi e si sostituiscono a vicenda. |
| Indirizzo condiviso | L'indirizzo che il router distribuisce come server DNS, detenuto da un solo Pi della sede alla volta. |
| keepalived | Il programma che sposta l'indirizzo condiviso tra i Pi. |
| Failover | Il passaggio dell'indirizzo condiviso a un altro Pi quando quello che lo detiene si guasta. |
| nebula-sync | Uno strumento separato che copia le impostazioni di Pi-hole da un Pi agli altri. |
| Gravity | Il database dei domini bloccati di Pi-hole, ricostruito dalle liste di blocco. |
| Teleporter | Il backup della configurazione proprio di Pi-hole. |
| Registro di audit | La registrazione di tutto ciò che è stato fatto su un Pi, ogni voce legata alla precedente. |

## Licenza e supporto {#licence}

DNS Pair Watch è © 2026 John Zeppos e rilasciato con licenza MIT. Puoi usarlo, copiarlo, modificarlo e condividerlo, anche a fini commerciali, purché la nota di copyright e la licenza lo accompagnino. È fornito senza alcuna garanzia. È stato scritto con l'aiuto dell'IA secondo il progetto e sotto la direzione di John Zeppos.

Pi-hole è un marchio registrato di Pi-hole LLC. Questo progetto non è affiliato né approvato da Pi-hole LLC. Se DNS Pair Watch ti è utile, valuta di sostenere anche Pi-hole.

Domande, idee e segnalazioni di errori sono benvenute sulla [pagina del progetto su GitHub](https://github.com/JZep2025/DNS-Pair-Watch). Puoi sostenere il lavoro futuro su [buymeacoffee.com/jzeppos](https://buymeacoffee.com/jzeppos).
