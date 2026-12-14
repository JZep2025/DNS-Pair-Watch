# Guida, DNS Pair Watch

@ Per iniziare

## Che cos'è DNS Pair Watch {#what}

DNS Pair Watch è una dashboard per chi usa Pi-hole su più di una macchina, perché il DNS continui a funzionare quando una di esse si guasta. La maggior parte usa una coppia a casa, un Pi principale e uno di riserva. Alcuni ne usano tre o più, o Pi in più luoghi, per esempio a casa e in ufficio. DNS Pair Watch gira su ognuno e li mostra uno accanto all'altro, così vedi a colpo d'occhio se ciascuno risponde, se bloccano tutti le stesse cose, quanto sono caldi e se ci sono aggiornamenti in attesa.

Si occupa anche del lavoro di routine, un Pi alla volta e solo mentre un altro Pi risponde al DNS: aggiornare le blocklist, aggiornare Pi-hole, installare gli aggiornamenti di sistema, riavviare, fare backup e copiarli altrove. E fornisce la prova che il tuo DNS è resiliente: una prova di failover che misura il passaggio, un rapporto mensile di disponibilità e un audit trail che mostra chi ha fatto cosa.

È un progetto indipendente. Non è creato, approvato né supportato da Pi-hole LLC, e lavora accanto a Pi-hole senza cambiare nulla di Pi-hole.

### Come funziona

Ogni Pi ha la propria copia, e ogni copia misura solo sé stessa. La pagina che apri chiede le misure a ogni Pi e le mette insieme. Per questo puoi aprire la dashboard da qualsiasi Pi, o dall'indirizzo condiviso, e vederli comunque tutti.

| Parte | Cosa fa |
|---|---|
| Misure | Ogni 2 minuti registra temperatura, una query di prova, limitazione, aggiornamenti in attesa, ventola, alimentazione e se il Pi detiene l'indirizzo condiviso. |
| Dettagli | Ogni 5 minuti registra hardware, versioni, server DNS, blocklist, stato dell'archiviazione, keepalived e nebula-sync, e prova tre servizi DNS pubblici (Quad9, Google e Cloudflare). |
| Server web | Serve la pagina e la cronologia sulla porta 8099, in IPv4 e IPv6. Gira come utente senza privilegi `nobody`. |
| Esecutori di attività | Piccoli servizi di sistema che eseguono le attività avviate dalla pagina, dopo che il server web ha verificato che puoi farlo. |
| Backup notturno | Un backup Teleporter della configurazione di Pi-hole alle 03:30, conservato sul Pi e copiato sulle destinazioni scelte. |

Il server web non esegue mai nulla da amministratore. Lascia una richiesta in una cartella, e un servizio di sistema avviato solo per quello la prende in carico. La parte rivolta alla rete resta così piccola e priva di poteri quanto possibile.

## Cosa ti serve {#need}

- Due o più macchine con Pi-hole versione 6, fino a otto. Funziona anche una sola macchina, ma allora niente può sostituirla.
- Raspberry Pi OS, Debian o Ubuntu in una versione che riceve ancora aggiornamenti, con systemd e Python 3.9 o più recente. Pi-hole gira anche su sistemi come Fedora o Alpine, che DNS Pair Watch non supporta.
- Pi-hole installato direttamente o in un container Docker. L'installatore trova il container, oppure lo indichi con `DPW_PIHOLE_CONTAINER`.
- Un indirizzo fisso per ogni Pi, IPv4 o IPv6.
- Extra facoltativi che la dashboard mostra quando li trova: un indirizzo condiviso con keepalived, nebula-sync per copiare le impostazioni tra i Pi, dnscrypt-proxy per il DNS cifrato, un SSD NVMe e una ventola. Una riga per qualcosa che non hai mostra un trattino.

### Hardware

| Parte | Minimo | Consigliato |
|---|---|---|
| Scheda | Raspberry Pi 3 B o Zero 2 W, o qualsiasi macchina a 64 bit con Debian o Ubuntu | Raspberry Pi 4 con 2 GB o più, o Raspberry Pi 5 |
| Memoria | 1 GB | 2 GB, e 4 GB per una rete d'ufficio o una vista centrale di molte installazioni |
| Archiviazione | una scheda SD da 8 GB con 4 GB liberi | un SSD NVMe o USB, o una scheda SD A2 ad alta resistenza da 32 GB |
| Rete | Wi-Fi | Ethernet via cavo |
| Alimentazione | l'alimentatore ufficiale | l'alimentatore ufficiale, ogni Pi su una presa propria, e un piccolo UPS per il router e un Pi |

DNS Pair Watch in sé è leggero: il suo servizio web usa circa 30 MB di memoria, una lettura costa qualche secondo di processore ogni due minuti, e cronologia, backup e audit trail restano ben sotto i 300 MB in un anno. Pi-hole da solo chiede 512 MB di memoria e 2 GB di spazio libero. La parte più pesante è il controllo del traffico sospetto, che legge un giorno di query ogni dieci minuti. Con 200.000 query al giorno ha richiesto circa 4 secondi su una piccola macchina x86: su un Pi 3 conta su un tempo più volte maggiore e per una rete trafficata preferisci un Pi 4 o un Pi 5.

Alcune letture esistono solo su certo hardware. Un Pi 5 misura la tensione d'ingresso e il consumo, un Pi 4 no. Le schede SD non hanno un sensore di temperatura.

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

Alla fine l'installer mostra l'indirizzo della dashboard, per esempio `http://192.168.1.10:8099`. Eseguirlo di nuovo mantiene impostazioni, utenti, audit trail, cronologia e backup.

### Più di due Pi, e più di un luogo

Installa DNS Pair Watch su ogni Pi con la stessa password admin. Poi apri **Impostazioni**, premi **Aggiungi un Pi** per ogni Pi in più, indica indirizzo e sede, e salva su ogni Pi. Esci e accedi di nuovo, così hai accesso anche ai nuovi Pi, e salva ancora una volta perché ricevano le stesse impostazioni.

Una sede è un luogo i cui Pi servono gli stessi dispositivi, di solito una casa o un ufficio. I Pi della stessa sede si sostituiscono a vicenda: un'attività che interrompe il DNS su uno di essi parte solo mentre un altro Pi di quella sede risponde. Ogni sede può avere il proprio indirizzo condiviso.

### Installare dal repository apt

DNS Pair Watch esiste anche come pacchetto Debian in un repository apt firmato. Gli aggiornamenti arrivano allora con i normali aggiornamenti di sistema, e apt verifica la firma di ogni pacchetto.

```
curl -fsSL https://raw.githubusercontent.com/JZep2025/DNS-Pair-Watch/apt/dnspairwatch-archive-keyring.gpg | sudo tee /usr/share/keyrings/dnspairwatch.gpg > /dev/null
echo "deb [signed-by=/usr/share/keyrings/dnspairwatch.gpg] https://raw.githubusercontent.com/JZep2025/DNS-Pair-Watch/apt ./" | sudo tee /etc/apt/sources.list.d/dnspairwatch.list
sudo apt update && sudo apt install dnspairwatch
sudo dnspairwatch-setup
```

`dnspairwatch-setup` fa le stesse domande di `install.sh` e accetta le stesse opzioni. Un Pi su cui DNS Pair Watch gira già viene aggiornato sul posto quando arriva il pacchetto. Il repository contiene esattamente l'installatore firmato dalla chiave di rilascio, quindi le due strade installano la stessa cosa. `sudo apt remove dnspairwatch` lo rimuove e conserva la cronologia, `sudo apt purge dnspairwatch` cancella anche quella.

## Primi passi dopo l'installazione {#first}

1. Apri la dashboard e premi **Accedi** nel menu a sinistra. Dopo un aggiornamento dalla versione 22 o precedenti, accedi come admin con il vecchio PIN e scegli una password.
2. Apri **Impostazioni**, controlla nomi, ruoli, indirizzi e sedi, e salva su ogni Pi.
3. In **Il mio account**, attiva l'accesso a due fattori.
4. Se usi HTTPS, rendi attendibile una volta l'autorità di certificazione di ogni Pi su ogni dispositivo, vedi [HTTPS](#https).
5. In **Avvisi**, configura almeno un canale e invia una prova.
6. In **Backup**, aggiungi una destinazione che non sia il disco del Pi.
7. Su ogni Pi, esegui l'autocontrollo: `sudo dnspairwatch-doctor`. Dovrebbe terminare senza nulla di guasto.

@ Uso quotidiano

## Leggere la dashboard {#read}

### Il menu a sinistra

In alto: il nome, la versione e la sua data, poi ogni Pi con il tempo di attività, se le liste sono allineate e quando nebula-sync è stato eseguito l'ultima volta. Sotto, le funzioni, la lingua e il tema colori. Su un telefono il menu si chiude nel pulsante **Menu**.

### Il riquadro in alto

**Serve la rete** mostra, per ogni sede, quale Pi detiene l'indirizzo condiviso. Avvisa quando più Pi lo rivendicano o quando nessuno lo detiene. **Impostazioni su ogni Pi** confronta blocklist, regole di consenso e blocco, gruppi, record DNS locali e server DNS di tutti i Pi. Quando differiscono, **mostra cosa** elenca ogni voce che solo alcuni Pi hanno. **Strumento di sincronizzazione** mostra quando nebula-sync ha copiato le impostazioni l'ultima volta.

### Le schede

Ogni Pi ha una scheda, e tutte le schede mostrano le stesse righe nello stesso ordine, così puoi leggere da una all'altra. Con più di una sede, le schede sono raggruppate sotto il nome della loro sede. Il punto accanto al nome è verde quando il DNS risponde, rosso quando non risponde e grigio quando il Pi non è raggiungibile o non invia nulla da 5 minuti.

| Sezione | Cosa vedi |
|---|---|
| Stato | Se il DNS risponde, e la quota di controlli superati nel periodo § L'ultima prova di failover e lo stato di keepalived § Tempo di risoluzione, tempo di attività e ultima misura |
| Aggiornamenti | Versioni di Pi-hole e aggiornamenti in attesa § nebula-sync, pacchetti di sistema e container Docker § La finestra di manutenzione, l'ultima attività e i pulsanti delle attività |
| Temperature, Alimentazione e raffreddamento | Temperatura di processore e SSD, limitazione § Ventola, tensione in ingresso e assorbimento su un Pi 5, energia consumata |
| Rete, Server DNS | Collegamento Ethernet e fonte di alimentazione § Dove Pi-hole invia le sue domande § dnscrypt-proxy con ogni server cifrato, il suo tempo di risposta e il più veloce |
| Blocklist, Query | Domini bloccati e ultimo aggiornamento di gravity § Query e quota bloccata nel periodo, contate in tempo reale ogni 15 secondi § Domini più bloccati e dispositivi più attivi |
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
| Aggiorna gravity ora | Scarica di nuovo le blocklist. Il DNS continua a funzionare. | Non entro 5 minuti dall'ultimo aggiornamento § Non mentre gira un'altra attività |
| Aggiorna Pi-hole | Esegue `pihole -up`. Il DNS di quel Pi si ferma per un paio di minuti. | Un altro Pi della sede risponde al DNS § Ricontrolla il DNS dopo |
| Cerca aggiornamenti | Aggiorna gli elenchi dei pacchetti, non installa nulla. | Stessi controlli |
| Installa aggiornamenti di sistema | Un aggiornamento completo che mantiene i tuoi file di configurazione. | Un altro Pi della sede risponde al DNS § Dice quando serve un riavvio |
| Aggiorna il firmware di avvio | Su un Pi 4 o Pi 5, scrive un firmware di avvio più recente durante un riavvio. Visibile solo se c'è un aggiornamento. | Un altro Pi della sede risponde al DNS § Non togliere corrente durante il riavvio |
| Aggiorna i container | Scarica immagini più recenti per ogni container Docker Compose e riavvia quelli cambiati. | Un altro Pi della sede risponde al DNS § Ricontrolla il DNS dopo |
| Sincronizza ora | Sul Pi che esegue nebula-sync, copia subito impostazioni, liste e record DNS locali sugli altri Pi. | Attende che nebula-sync segnali il successo § Controlla poi che ogni altro Pi della sede risponda |
| Prova di failover | Sul Pi che detiene l'indirizzo condiviso, misura il passaggio, vedi [Dimostrare la resilienza](#proof). | keepalived viene sempre ripreso |
| Aggiorna la dashboard | Installa l'ultima versione di DNS Pair Watch da GitHub, mantenendo tutto ciò che hai impostato. | Installa solo una versione firmata con la chiave di rilascio § Il DNS non ne risente |
| Server proxy, Applica | Sceglie quali server cifrati può usare dnscrypt-proxy. | Rimette l'elenco precedente se poi il DNS non risponde |
| Riavvia | Riavvia il Pi. Resta fuori rete per circa un minuto. | Un altro Pi della sede risponde al DNS |
| Esegui backup ora, Scarica | Fa un backup Teleporter, o ne scarica uno degli ultimi 14. | I backup sono leggibili solo dalla dashboard |

Aggiorna un Pi, aspetta che la sua scheda mostri completato, e solo allora aggiorna il successivo. La pagina rifiuta una seconda attività mentre una è in corso. Un Pi da solo nella sua sede può comunque fare backup e aggiornare la dashboard, ma le attività che interrompono il DNS aspettano che abbia un compagno. Il pulsante **Pi-hole** di ogni scheda apre l'interfaccia web di Pi-hole di quel Pi. **Terminale** apre il terminale del tuo computer con `ssh` verso quel Pi, con l'utente SSH delle impostazioni.

Se non hai effettuato l'accesso quando premi un pulsante di attività, si apre l'accesso e dice quale attività aspetta. L'attività parte appena hai effettuato l'accesso, e un messaggio in cima alla pagina conferma che è partita.

## Cercare, consentire e bloccare un nome {#lookup}

In **Cerca un nome**, scrivi un nome come example.com e premi **Cerca**. Ogni Pi risponde allora per sé: se blocca il nome o lo risolve, in quanto tempo, e quali delle sue blocklist, allowlist e regole proprie contengono il nome, regole regex comprese. Una differenza tra i Pi si vede subito, per esempio quando solo uno di loro ha una regola.

Un operatore o un admin vede dei pulsanti sotto la risposta. **Consenti su ogni Pi** e **Blocca su ogni Pi** aggiungono il nome con i comandi propri di Pi-hole, `pihole allow` e `pihole deny`, su ogni Pi. Quando un Pi ha già una tale regola, un pulsante la rimuove di nuovo su ogni Pi. Pi-hole ricarica le sue liste senza fermare il DNS, quindi funziona anche su un Pi da solo nella sua sede, e ogni modifica è nell'audit trail. In **Dispositivi rumorosi**, **cerca** accanto a un nome bloccato inserisce il nome per te.

## Traffico sospetto {#threats}

Sotto i dispositivi rumorosi, **Traffico sospetto in questo periodo** elenca i dispositivi le cui domande DNS somigliano a uno di quattro comportamenti.

- **Nomi generati da una macchina.** Un malware che cerca il suo server di controllo prova ogni giorno molti nomi dall'aspetto casuale, la maggior parte dei quali non esiste. Un dispositivo compare quando in un giorno ha chiesto almeno dieci nomi del genere e la maggior parte è risultata inesistente.
- **Possibile tunneling DNS.** I dati possono uscire da una rete nascosti nelle domande DNS, come una serie di nomi lunghi, casuali e sempre diversi sotto un solo dominio, spesso chiedendo record TXT. Un dispositivo compare quando ha inviato molti nomi del genere sotto un solo dominio.
- **Newly Registered Domain.** Un dominio registrato nelle ultime settimane. Vedi [Sicurezza](#security).
- **Contatto regolare.** Lo stesso nome insolito chiesto a intervalli rigidi. Solo mostrato, mai segnalato con un avviso.

Antivirus, filtri di posta, reti di distribuzione dei contenuti e ricerche inverse fanno cose simili di proposito e sono esclusi. Un risultato merita un'occhiata, non è un verdetto: apri il dispositivo per vedere tutto ciò che ha chiesto e cerca il nome. Quando sai che un dominio è innocuo, un admin preme **Ignora** e da allora ogni Pi lo esclude. **osserva di nuovo** annulla la scelta.

Si può inviare un avviso quando un dispositivo mostra traffico sospetto, una volta al mese per dispositivo e comportamento. In Home Assistant il numero di risultati dell'ultimo giorno è un sensore.

Ogni rilevamento mostra la sua tecnica MITRE ATT&CK. **Quarantine** accanto a un rilevamento mette quel dispositivo in quarantine su ogni Pi.

## Lingua e colori {#language}

La dashboard e questa guida sono in inglese, tedesco, francese, italiano, spagnolo e greco, e ogni lingua ha la sua pagina di guida. Scegli la lingua in fondo al menu, e ogni browser ricorda la sua scelta. La prima volta la pagina segue la lingua del tuo browser. Date, numeri e durate seguono la lingua. Nomi, domini e indirizzi che arrivano dai Pi restano come sono. Chiaro, Scuro o Sistema imposta i colori.

@ Amministrazione

## Impostazioni {#settings}

Apri **Impostazioni** nel menu. Il salvataggio richiede un admin. Ogni Pi tiene la propria copia delle impostazioni, quindi salva su ogni Pi.

| Impostazione | A cosa serve |
|---|---|
| Nome | Come si chiama il Pi sulla sua scheda e nei grafici. |
| Ruolo | Un'etichetta breve come Master o Backup, usata in legende, pulsanti e tabella degli eventi. |
| Indirizzo | L'indirizzo IPv4 o IPv6 fisso del Pi. Gli indirizzi IPv6 si scrivono come al solito, per esempio `fd00::10`. |
| Nome DNS | Solo per un certificato Let's Encrypt: un nome completo come pihole.example.org, vedi [HTTPS](#https). |
| Utente SSH | L'utente per il pulsante Terminale, per esempio `pi`. |
| Sede | Il luogo a cui appartiene il Pi. I Pi della stessa sede si sostituiscono a vicenda. |
| Indirizzo condiviso | Uno per sede: l'indirizzo keepalived che il router distribuisce come server DNS e che passa a un altro Pi della sede quando uno si guasta. Lascialo vuoto se non lo usi. |
| Temperature di avviso e di allarme | Dalla temperatura di avviso i valori appaiono in rosso. L'allarme è una linea sul grafico e la soglia degli avvisi. Un Pi si limita a 80 °C. |
| Porta e HTTPS | Dove ascolta la dashboard e se cifra. Cambiarli riavvia la dashboard, e la pagina passa al nuovo indirizzo. |
| Tutti devono accedere | Nasconde la dashboard a chiunque non abbia effettuato l'accesso. |

**Aggiungi un Pi** aggiunge un Pi, fino a otto, e **Rimuovi questo Pi** ne rimuove uno. Un nuovo nome di sede riceve subito il proprio campo per l'indirizzo condiviso.

## Utenti, ruoli e accesso a due fattori {#users}

Chi cambia qualcosa accede con il proprio nome, così l'audit trail mostra chi ha fatto cosa. **Accedi** ti collega a ogni Pi per 12 ore. La sessione resta in questo browser e viene inviata con ogni richiesta, mai come cookie, così nessun altro sito può agire a tuo nome.

| Ruolo | Può |
|---|---|
| lettore | Vedere la dashboard |
| operatore | Tutto ciò che può un lettore § Eseguire attività, riavviare un Pi, sincronizzare, fare e scaricare backup |
| admin | Tutto ciò che può un operatore § Cambiare impostazioni e certificati § Gestire utenti, avvisi, backup, manutenzione e integrazioni § Leggere ed esportare l'audit trail |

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

### Gli stessi utenti su ogni Pi

Ogni modifica a un utente viene inviata a ogni Pi su cui hai effettuato l'accesso. La sezione **Utenti** confronta anche un'impronta di utenti, password, ruoli e impostazioni a due fattori di ogni Pi. Se differiscono, per esempio dopo aver installato un Pi nuovo o sostituito con una propria password admin, la sezione lo segnala e propone di **copiare gli utenti** del primo Pi **su ogni altro Pi**. Accedi prima al nuovo Pi con la password data alla sua installazione, poi premi il pulsante. La copia comprende gli hash delle password e i segreti a due fattori, così ognuno accede ovunque come prima. Gli utenti che esistevano solo sull'altro Pi lì vengono rimossi e disconnessi. La copia è rifiutata se lascerebbe un Pi senza admin o ti toglierebbe il tuo ruolo di admin.

## Avvisi {#alerts}

Un admin imposta gli avvisi in **Avvisi** e li salva su ogni Pi. Ogni Pi controlla una volta al minuto se il DNS risponde su sé stesso e su ogni altro Pi, se supera la linea di allarme, se l'indirizzo condiviso è passato a lui, se nebula-sync è fallito, se l'archiviazione segnala usura o errori, se una finestra di manutenzione è fallita e se un certificato scade entro tre settimane. Poiché ogni Pi controlla gli altri, un avviso arriva anche quando un Pi è del tutto spento, e lo invia un solo Pi: il primo dell'elenco che risponde ancora.

Un problema riceve un messaggio, un promemoria ogni poche ore finché dura, e un messaggio di ritorno alla normalità quando finisce. Una pausa e un limite orario evitano che un'ora storta inondi il tuo telefono. **Invia un test** verifica i canali salvati.

Altre due opzioni: un avviso quando le blocklist di Pi-hole non sono state aggiornate da oltre una settimana, il che di solito significa che il suo aggiornamento settimanale fallisce, e un riepilogo ogni lunedì mattina in cui ogni Pi dice com'è andata la sua settimana: DNS risposto, query e quota bloccata, il momento più caldo, gli aggiornamenti in attesa, il suo ultimo backup, il suo audit trail e se gli altri Pi rispondono.

I controlli di sicurezza aggiungono avvisi propri, ognuno con il suo interruttore: qualcosa cambia su un Pi stesso, il DHCP o il router distribuisce un altro server DNS, un nuovo dispositivo inizia a usare i Pi, un dispositivo smette di interrogare i Pi, viene chiesto un nome canary, viene usato un Newly Registered Domain (spento di default) e un vulnerability scan è terminato. Vedi [Sicurezza](#security).

| Canale | Come configurarlo |
|---|---|
| ntfy | Installa l'app ntfy e iscriviti a un argomento difficile da indovinare § Inserisci qui lo stesso argomento, il server resta https://ntfy.sh se non hai il tuo |
| Telegram | Scrivi a @BotFather, invia /newbot e copia il token § Invia un messaggio al tuo bot, apri https://api.telegram.org/bot<token>/getUpdates e copia l'ID della chat |
| Email | Qualsiasi casella che permette SMTP, per esempio smtp.office365.com, porta 587 con STARTTLS § Molti provider chiedono una password per le app |
| WhatsApp | Usa CallMeBot, un gateway gratuito per uso personale § Aggiungi +34 644 66 32 62 ai contatti e invia: I allow callmebot to send me messages § Inserisci la chiave API della risposta e il tuo numero con prefisso internazionale |

Token, password e chiavi restano sui Pi e appaiono come asterischi nella pagina. Ogni avviso inviato, e ogni invio fallito, è nell'audit trail.

### Altri canali

| Canale | Come configurarlo |
|---|---|
| Viber | L'API dei bot di Viber richiede un bot tuo, che Viber approva su richiesta § Viber applica un canone mensile ai bot creati da febbraio 2024 § Inserisci il token del bot e il tuo id utente Viber, che il bot riceve quando gli scrivi la prima volta |
| Slack | In Slack crea un'app con Incoming Webhooks per il canale § Incolla l'indirizzo del webhook, che inizia con https://hooks.slack.com |
| Microsoft Teams | Nel canale apri Workflows e aggiungi il modello Post to a channel when a webhook request is received § Incolla l'indirizzo che ti dà § L'avviso arriva come scheda |
| Discord | Impostazioni del canale, Integrazioni, Webhook, Nuovo webhook § Incolla il suo indirizzo |
| Gotify | Crea un'applicazione sul tuo server Gotify § Inserisci l'indirizzo del server e il token dell'applicazione |
| Pushover | Inserisci la tua chiave utente e il token di un'applicazione creata su pushover.net |
| PagerDuty | Aggiungi a un servizio un'integrazione Events API v2 § Inserisci la sua chiave di integrazione § Un problema apre un incidente e il suo messaggio di ritorno alla normalità risolve lo stesso incidente |
| Webhook | Qualsiasi cosa accetti un POST JSON, come n8n, Node-RED o uno script tuo § Il messaggio contiene titolo, testo, urgenza, tipo di problema e ora § Si può aggiungere un token Bearer |
| Home Assistant | Invia ogni avviso anche via MQTT, vedi [Home Assistant e altri sistemi](#integrations) |

## Home Assistant e altri sistemi {#integrations}

Un admin li configura in **Integrazioni** e li salva su ogni Pi.

### Home Assistant via MQTT

Inserisci il broker, di solito il componente aggiuntivo Mosquitto di Home Assistant, con utente e password, e premi **Prova il broker**. Ogni Pi compare allora da solo in Home Assistant come dispositivo, tramite il discovery MQTT, con questi sensori: DNS risponde, tiene l'indirizzo condiviso, problema (con i problemi attuali come attributi), temperatura del processore, tempo di risposta DNS, query e bloccati oggi, quota bloccata, aggiornamenti di sistema in attesa, attivo da, nomi sospetti oggi e l'ultimo avviso. Ogni Pi riferisce ogni due minuti, e i suoi sensori diventano non disponibili dieci minuti dopo l'ultimo invio: così lì compare un Pi guasto.

Spunta **Invia gli avvisi anche via MQTT** in **Avvisi**, e ogni avviso arriva anche sul topic `dnspairwatch/<Pi>/alert` come JSON, pronto per un'automazione, per esempio far lampeggiare una luce o parlare un altoparlante.

### Heartbeat

Un Pi senza corrente o senza linea non può inviare un avviso. L'**heartbeat** copre questo caso: ogni due minuti, finché il DNS risponde, ogni Pi chiama un indirizzo che gli dai, per esempio un controllo su healthchecks.io o un monitor push in Uptime Kuma. Quando le chiamate si fermano, quel servizio ti avvisa. Dai a ogni Pi il suo controllo, così sai quale si è fermato.

### Monitor di disponibilità, Prometheus e Grafana

`/api/health` risponde 200 su ogni Pi finché risponde al DNS e la sua ultima lettura è recente, altrimenti 503, senza accesso. `/metrics` fornisce le letture in formato Prometheus. Il repository contiene una dashboard pronta per Grafana, `contrib/grafana-dashboard.json`, e regole di avviso per Prometheus, `contrib/prometheus-rules.yml`. Il syslog verso un SIEM è descritto in [L'audit trail](#audit).

### Avvisi e rilevamenti verso un SIEM

Il syslog in **Integrazioni** invia ogni voce di audit. Spunta **Invia anche ogni avviso e rilevamento** e seguono avvisi, ritorni alla normalità e rilevamenti, ognuno come un oggetto JSON con il tipo, una gravità da 0 a 10, il testo e le sue tecniche MITRE ATT&CK. Scegli il formato JSON o CEF, che leggono ArcSight, QRadar e Microsoft Sentinel. Splunk riceve gli stessi eventi dal suo HTTP Event Collector (HEC): indica indirizzo e token e premi **Invia un evento di prova**. Per un agent Wazuh o Elastic installato sui Pi, spunta il file JSON lines, scritto in `/var/lib/dnspairwatch/events/events.jsonl` e ruotato a 10 MB. Il repository contiene un decoder Wazuh, le regole e i passaggi in `contrib/wazuh`.

### Reputazione dei domini

Con una Auth-Key gratuita di abuse.ch (da auth.abuse.ch) o una chiave API gratuita di VirusTotal, **Verifica la reputazione** sotto un nome cercato chiede a URLhaus, ThreatFox e VirusTotal cosa ne sanno. Viene inviato solo il nome cercato.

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

In ogni sede i Pi procedono uno dopo l'altro. Prima i Pi che non servono la rete, per ultimo quello che detiene l'indirizzo condiviso. Ogni Pi successivo inizia dopo l'attesa impostata, 45 minuti di base, e solo quando ogni Pi prima di lui ha finito in buona salute e risponde al DNS. Altrimenti salta questa finestra, e un avviso spiega perché. Un passaggio fallito ferma l'esecuzione di quel Pi. Le sedi non si aspettano tra loro. Ogni scheda mostra com'è andata la sua ultima finestra, e ogni passaggio è nell'audit trail.

## Cronologia impostazioni {#history}

Ogni modifica salvata in Impostazioni, Avvisi, Backup, Manutenzione e Integrazioni conserva una versione, le ultime 60 su ogni Pi. In **Cronologia impostazioni** vedi chi ha cambiato cosa e quando, confronti qualsiasi versione con ora e la ripristini. Il ripristino conserva prima le impostazioni attuali come versione, così puoi sempre tornare indietro. **Esporta le impostazioni** le scarica come file, e **Importa un file** applica un tale file a ogni Pi, il modo più rapido anche per configurare nuovi Pi allo stesso modo. Password, token e chiavi non lasciano mai i Pi: un file esportato ha asterischi al loro posto, e un ripristino o un'importazione mantiene quelli impostati ora. Gli utenti non ne fanno parte.

## Vista centrale {#central}

La **Vista centrale** mostra più installazioni una accanto all'altra, per esempio le case della tua famiglia o gli uffici che segui, ognuna con i suoi Pi, se rispondono al DNS, i loro problemi, le query al giorno e la versione.

1. Su ogni installazione da osservare accedi come admin, apri **Integrazioni** e premi **Crea un token per una vista centrale**. Copia l'indirizzo e il token mostrati. Il token legge solo un riepilogo e non può fare altro.
2. Sulla tua installazione apri **Vista centrale**, premi **Aggiungi un'installazione**, dai un nome, l'indirizzo e il token e premi **Salva su questo Pi**.
3. Premi **Chiedi ora** per vederle subito. Da allora questo Pi chiede a ognuna ogni due minuti.

Chiede questo Pi, non il tuo browser, quindi la pagina funziona ovunque tu raggiunga la tua dashboard. Al primo contatto via HTTPS ricorda il certificato dell'installazione e si rifiuta di inviare il token a una macchina che in seguito ne mostra un altro. Dopo aver cambiato certificato lì di proposito, premi **Dimentica il suo certificato**. Raggiungi le installazioni altrove tramite una VPN come WireGuard o Tailscale, mai aprendo una porta verso internet. Si può inviare un avviso quando un'installazione non è raggiungibile o uno dei suoi Pi smette di rispondere al DNS.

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

In **Rapporto** un admin sceglie un mese e vede, o scarica in PDF, la disponibilità DNS, ogni interruzione con la sua durata, il tempo medio di ripristino, ogni spostamento di un indirizzo condiviso, ogni prova di failover e ogni attività di manutenzione e modifica da tutti gli audit trail. Una sede conta come disponibile in un intervallo di 2 minuti quando almeno uno dei suoi Pi ha risposto al controllo DNS. Con più sedi, il servizio conta come disponibile solo quando ogni sede che ha riferito era disponibile, e il rapporto mostra anche ogni sede. Un'impronta SHA-256 dei dati viene scritta nell'audit trail quando si crea il PDF, così una copia si può verificare in seguito. Per un rapporto completo ogni Pi deve essere raggiungibile e devi aver effettuato l'accesso su ciascuno.

### Monitoraggio e SIEM

Ogni Pi serve metriche Prometheus su `/metrics`: DNS attivo, tempo di risoluzione, temperatura, indirizzo condiviso, query delle ultime 24 ore, backup, nebula-sync e integrità dell'audit trail. In **Integrazioni** un admin crea un token per le metriche, che Prometheus invia come token Bearer. Lì ogni voce di audit può anche andare via syslog (RFC 5424, UDP o TCP) a Wazuh, Splunk, Graylog o un altro SIEM, il che conserva anche una copia dell'audit trail fuori dai Pi.

Per un servizio di monitoraggio come Uptime Kuma, `/api/health` risponde 200 finché il Pi risponde al DNS e la sua ultima lettura ha meno di dieci minuti, altrimenti 503. Non chiede l'accesso e non dice altro.

## L'audit trail {#audit}

Ogni Pi registra ogni accesso, accesso fallito e blocco, ogni attività con chi l'ha richiesta e come è finita, ogni modifica di impostazioni, utenti e certificati, ogni download di backup e ogni aggiornamento. Ogni voce porta l'hash della precedente, così modificare, rimuovere o inserire una voce interrompe la catena da quel punto. **Audit trail** mostra le voci più recenti con l'esito di quel controllo, ed esporta l'intero registro in CSV o righe JSON. Conserva esportazioni regolari altrove: chi ha pieni diritti su un Pi potrebbe riscriverne la catena, ma non le copie che già possiedi.

Quando il registro di un Pi supera 10 MB, viene compresso in un archivio sigillato accanto e la catena prosegue in un file nuovo. L'impronta di ogni archivio e l'ultimo anello della catena sono conservati in `anchor.json`, così il controllo si accorge di un archivio modificato o rimosso. Le esportazioni e il rapporto PDF leggono ancora gli archivi, e `sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py verify --full` controlla anche ogni archivio riga per riga.

@ Sicurezza

## Sicurezza {#security}

Un admin apre **Sicurezza** nella barra laterale. I Pi vedono ogni nome che un dispositivo chiede e ciò che accade sui Pi stessi. Non è un EDR né un SIEM: nulla qui può guardare dentro un portatile o un telefono. Coglie ciò che il DNS rivela, risponde a livello DNS e passa tutto al tuo SIEM, se ne hai uno. Ogni rilevamento indica la sua tecnica MITRE ATT&CK, così un SIEM lo archivia nel posto giusto.

### Controllo dei Pi

Ogni due minuti ogni Pi controlla se stesso come root e conserva ciò che sapeva l'ultima volta dove solo root può cambiarlo. Arriva un avviso quando:

- qualcuno accede via SSH da un indirizzo che questo Pi non ha mai visto, o ci sono molti accessi SSH falliti in dieci minuti (dieci di default),
- un utente entra nei gruppi sudo, le regole sudo cambiano o viene aggiunta una chiave SSH a un account,
- cambia la password admin, la password per le app o il segreto a due fattori di Pi-hole,
- le adlist o i server DNS upstream di Pi-hole cambiano senza che la dashboard l'abbia chiesto. Una modifica fatta dalla dashboard viene registrata ma non segnalata. Una modifica copiata da nebula-sync compare anche sul backup.

Il primo giro impara soltanto ciò che c'è, quindi l'installazione non genera mai avvisi.

### Rete

Ogni 30 minuti ogni Pi chiede ai server DHCP della rete cosa distribuirebbero, con un indirizzo inventato che non prende mai un lease, e legge quali server DNS il router annuncia per IPv6. Arriva un avviso quando il DHCP distribuisce un server DNS che non è uno dei Pi, quando risponde un secondo server DHCP o quando gli annunci del router IPv6 indicano un altro server DNS. Gli aggiornamenti del firmware dei router spesso azzerano questa impostazione senza avvisare, e allora tutta la casa aggira Pi-hole. Gli indirizzi accettabili, come gli indirizzi IPv6 dei Pi, vanno nelle impostazioni.

La stessa tabella mostra le protezioni di Pi-hole contro i dispositivi che passano di nascosto a un altro resolver: il dominio canary di Firefox, iCloud Private Relay e i designated resolver. **Attiva** accende su ogni Pi quella spenta.

### Dispositivi

Ogni 30 minuti ogni Pi guarda tramite ARP quali dispositivi sono presenti nelle sue reti locali, così compare anche un dispositivo che non usa mai i Pi. Seguono tre liste:

- **Non interrogano più i Pi**: un dispositivo presente da ore che interrogava i Pi e da 12 ore (l'impostazione) non ne interroga nessuno. Molto probabilmente usa un altro server DNS o DNS over HTTPS. Anche una TV in standby può comparire qui, quindi **Ignora** quando lo sai.
- **Nuovi dispositivi**: un indirizzo MAC che Pi-hole non ha mai visto inizia a fare domande.
- **Presenti ma non hanno mai interrogato i Pi**: spesso uno switch, un access point o una stampante. Un telefono o un portatile qui usa un altro server DNS.

Premi una volta **Collega i Pi**. I Pi condividono allora una chiave che conoscono solo loro e confrontano i dispositivi, così un dispositivo che interroga un solo Pi non sembra silenzioso sull'altro. Il rilevamento resta sempre parziale, perché i Pi non vedono mai il traffico che li aggira.

### Quarantine

**Quarantine**, accanto a un dispositivo di queste liste, accanto a un rilevamento sospetto o per qualsiasi indirizzo scritto, mette il dispositivo in un gruppo Pi-hole tutto suo su ogni Pi. Ogni nome che chiede viene allora bloccato, tranne una breve allowlist nelle impostazioni, per esempio il server di aggiornamento del tuo antivirus. **Fai uscire** lo rimette esattamente nei gruppi in cui era prima. Quarantine impedisce a un dispositivo di trovare i suoi server per nome. Non ferma un dispositivo che usa direttamente gli indirizzi o un altro server DNS, quindi staccagli la spina o bloccalo anche sul router quando conta. I Pi, l'indirizzo condiviso e il router non possono andare in quarantine, e la disinstallazione fa prima uscire ogni dispositivo.

Una voce dell'Allowlist che inizia con `*.`, come `*.push.apple.com`, lascia passare il nome e ogni nome sotto di esso. Un dispositivo in Quarantine viene preso su ogni indirizzo che i Pi conoscono per il suo indirizzo MAC, e resta preso quando riceve un nuovo indirizzo, perché ogni Pi controlla ogni due minuti.

### Blocklist Threat Intelligence

Un clic aggiunge una lista curata a ogni Pi e aggiorna gravity. I Threat Intelligence Feeds di HaGeZi raccolgono i feed di abuse.ch, phishing, truffe e malware in una lista: mini va bene per un Pi 3 o uno Zero 2 W, medium è la scelta abituale, full richiede un Pi 4 o 5. Scegline una, si includono a vicenda. La lista dei server DNS cifrati (DoH, DoT, DoQ) impedisce ai dispositivi di aggirare Pi-hole con un proprio DNS cifrato. Pi-hole continua a rispondere mentre gravity viene ricostruito.

### Nomi canary

Inventa due o tre nomi che sembrino interessanti a un intruso, come `backup-nas.home` o `vpn-admin.home`, e aggiungili nelle impostazioni. Nulla di legittimo li chiede mai, quindi qualsiasi query per uno di essi, o per un nome sotto, genera subito un avviso con il dispositivo che ha chiesto. Non costa nulla e quasi mai dà falsi allarmi.

### Newly Registered Domains e contatti regolari

In **Traffico sospetto** compaiono altri due schemi. Un dispositivo che usa un dominio registrato nelle ultime settimane (14 giorni di default), secondo una lista pubblica rinnovata ogni giorno, viene elencato, perché phishing e malware vivono soprattutto su domini nuovi. Questo avviso è spento di default. Un dispositivo che chiede lo stesso nome insolito a intervalli molto regolari compare come **Contatto regolare**, come un malware che si fa vivo con il suo server. Programmi di aggiornamento e orologi fanno lo stesso, quindi viene solo mostrato, mai segnalato con un avviso.

### Esportazione delle prove

Scegli un dispositivo e fino a 31 giorni e premi **Scarica le prove**. Lo zip contiene ogni query di quel dispositivo dal Pi che serve la pagina, un manifesto e la loro impronta SHA-256. La stessa impronta va nell'audit trail, la cui catena di hash mostra poi che l'esportazione non è stata modificata. Sono inclusi gli altri indirizzi dello stesso dispositivo (lo stesso indirizzo MAC).

### Vulnerability scan

Solo per le tue reti. Indica le reti da scansionare, o lascia vuoto per le reti del Pi, scegli quante porte e spunta la casella che conferma che queste reti e ogni dispositivo che contengono sono tuoi, o che hai il permesso scritto del proprietario. In un ufficio, ottieni prima questo permesso per iscritto. Scansionare reti o dispositivi che non possiedi o non gestisci è illegale in molti paesi. La scansione usa nmap, lo installa la prima volta ed è limitata agli intervalli privati, niente più ampio di un /20 e 4096 indirizzi alla volta, a un ritmo tranquillo. Elenca le porte aperte rischiose in una rete di casa o d'ufficio, come Telnet, SMB, RDP, VNC, un'API Docker aperta o un dispositivo che risponde al DNS da sé. Con la casella CVE spuntata, lo script vulners di nmap cerca anche le vulnerabilità note delle versioni trovate, inviando nomi dei prodotti e versioni a vulners.com.

## Collegare ResSec Control {#ressec}

ResSec Control, il prodotto di Resilience Guard per la postura di sicurezza, può leggere ciò che vedono i Pi e agire di conseguenza tramite la link API. Legge i dispositivi e i rilevamenti, invia nomi per i dispositivi, scarica l'esportazione delle prove di un dispositivo e mette un dispositivo in Quarantine o lo fa uscire. La link API risponde solo in HTTPS, sulla porta e con il certificato del Dashboard, e solo a un token di collegamento. Un token di collegamento non apre nient'altro sul Pi, e un utente che ha fatto l'accesso non può usare la link API.

1. Attiva HTTPS in **Impostazioni**, vedi [HTTPS](#https). Senza HTTPS la link API non risponde affatto.
2. In **Sicurezza**, sotto **Sistemi collegati**, dai al token un nome come `ResSec on NAS`, lascia spuntati i quattro scope e inserisci l'indirizzo del NAS su cui gira ResSec Control, per esempio `192.168.2.10`, così il token funziona solo da quell'indirizzo. Una data di scadenza è facoltativa.
3. Premi **Crea il token** e copialo. Viene mostrato solo questa volta, e il Pi ne conserva solo l'impronta. Se va perso, ritiralo e creane uno nuovo.
4. Dai a ResSec Control l'indirizzo del Pi, il token e l'impronta del certificato mostrata accanto al nome del Pi. ResSec confronta quell'impronta con il certificato che legge e non invia nulla se sono diverse.
5. Con i Pi collegati, premi **Copia su** accanto al token, così lo stesso token funziona anche sull'altro Pi.

Cosa permette ogni scope:

- `read`: i dispositivi con il loro stato, i rilevamenti e gli avvisi, e i dispositivi in Quarantine.
- `names`: inviare i nomi, i proprietari e i livelli di protezione che ResSec tiene per i dispositivi. I Pi mostrano il nome accanto all'indirizzo con il segno **gestito da ResSec** e per questo non cambiano mai Pi-hole.
- `evidence`: scaricare l'esportazione delle prove di un dispositivo per al massimo 31 giorni, lo stesso zip di **Scarica le prove**. L'audit trail nomina il token.
- `quarantine`: mettere un dispositivo in Quarantine e farlo uscire. L'Allowlist di ResSec si aggiunge a quella delle impostazioni, e l'elenco mostra chi l'ha chiesto e perché, per esempio by john (ResSec).

**Ritira** ferma subito un token. Ogni token creato, ogni Quarantine tramite un token, ogni richiesta rifiutata e ogni ritiro finisce nell'audit trail con il nome del token. Un token può fare 60 richieste al minuto.

## HTTPS e l'autorità di certificazione privata {#https}

Senza HTTPS la dashboard e la tua password viaggiano in chiaro nella rete. In una rete privata di cui ti fidi è accettabile, e HTTPS è meglio non appena altre persone o dispositivi ospiti la condividono.

Spunta **Usa HTTPS** in Impostazioni e salva su ogni Pi. Ogni Pi crea allora la propria piccola autorità di certificazione e firma un certificato per i propri indirizzi e per l'indirizzo condiviso della sua sede. L'autorità può garantire solo indirizzi delle tue reti domestiche e i nomi propri di quel Pi, così nemmeno chi la rubasse potrebbe falsificare un altro sito. Il Pi rinnova il certificato un mese prima della scadenza, e i dispositivi che si fidano dell'autorità accettano il nuovo senza avvisi.

### Rendere attendibile ogni Pi una volta

Apri ogni Pi una volta in HTTPS e accetta l'avviso. Poi in Impostazioni usa **Scarica l'autorità di certificazione** per ogni Pi e rendi attendibile quel file su ogni dispositivo. Controlla che l'impronta SHA-256 mostrata corrisponda a quella del tuo dispositivo.

| Dispositivo | Passaggi |
|---|---|
| Mac | Fai doppio clic sul file, Accesso Portachiavi lo aggiunge § Fai doppio clic su DNS Pair Watch CA, apri Fidati, imposta Quando si utilizza questo certificato su Fidati sempre § Chiudi il browser e riapri la dashboard |
| iPhone o iPad | Apri il link in Safari e consenti il download § Impostazioni, Generali, VPN e gestione dispositivi, installa il profilo § Impostazioni, Generali, Info, Impostazioni certificati, attiva l'attendibilità completa |
| Windows | Fai doppio clic sul file, Installa certificato, Utente corrente § Mettilo in Autorità di certificazione radice attendibili § Riavvia il browser |

Dopo aver cambiato l'indirizzo di un Pi, premi **Crea nuovi certificati**. Un indirizzo nella stessa rete domestica mantiene la stessa autorità. Un certificato nomina solo indirizzi che la sua autorità può garantire. Per coprire indirizzi IPv6 con un'autorità creata prima della versione 30, rimuovi `/var/lib/dnspairwatch/tls/ca.pem` e `ca.key` su quel Pi, premi **Crea nuovi certificati** e rendi attendibile la nuova autorità ancora una volta.

Per usare un tuo certificato, installalo con `DPW_CERT` e `DPW_KEY`. Un Pi che non riesce a caricare il certificato torna al semplice HTTP, così puoi sempre raggiungerlo.

### Let's Encrypt per un nome tuo

Quando raggiungi la dashboard con un nome tuo, come pihole.example.org, ogni browser si fida di un certificato di Let's Encrypt senza installare nulla. DNS Pair Watch lo ottiene tramite un record DNS, quindi non serve aprire alcuna porta verso internet. La zona del nome deve essere su Cloudflare.

1. In Cloudflare crea un token API con il permesso di modificare il DNS di quella zona.
2. In **Impostazioni** dai a ogni Pi il suo **nome DNS**, attiva HTTPS e salva su ogni Pi.
3. In **Let's Encrypt** inserisci il token e, se vuoi, un indirizzo email per gli avvisi di scadenza, spunta il Subscriber Agreement dopo averlo letto e premi **Ottieni i certificati Let's Encrypt**. Prova prima il servizio di test se vuoi verificare la configurazione senza consumare i limiti di Let's Encrypt.

Ogni Pi installa certbot se serve, dimostra il suo nome e riavvia la sua dashboard. Da allora aprila con il suo nome. certbot rinnova il certificato da solo, e arriva un avviso se un rinnovo non riesce. Anche i Pi si raggiungono tra loro con quei nomi e verificano i certificati come per qualsiasi sito.

## Versioni firmate {#signed}

Ogni versione porta una firma, `install.sh.sig`, fatta con la chiave di rilascio di DNS Pair Watch. Ogni Pi conserva la metà pubblica di questa chiave, e **Aggiorna la dashboard** e la finestra di manutenzione installano un download solo se la firma corrisponde. Per verificare a mano un installer scaricato:

```
echo 'dpw-release namespaces="dpw-release" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHd05FG0/NP9ELBqe5Dh+iasHjUNvSbMQCBj3oT2/SjN' > allowed_signers
ssh-keygen -Y verify -f allowed_signers -I dpw-release -n dpw-release -s install.sh.sig < install.sh
```

La risposta deve essere Good "dpw-release" signature. L'impronta della chiave è `SHA256:43mBndPgU/3X15CVIcLjbdW6zb6eeeQwJjqHNK3bWoI`.

## Vederlo fuori casa {#remote}

Non aprire mai la porta della dashboard verso Internet sul router. Usa invece un collegamento di rete privato. Tailscale funziona bene: installalo su un Pi, annuncia la rete di casa come route di sottorete, approvala e installa Tailscale sul portatile o sul telefono. Una VPN WireGuard sul router fa lo stesso. Anche i Pi in sedi diverse hanno bisogno di un tale collegamento tra loro, per vedersi e controllarsi.

Per aprire la dashboard come app: in Safari su Mac **File**, **Aggiungi al Dock**, in Chrome **Trasmetti, salva e condividi**, **Crea scorciatoia**, **Apri come finestra**, in Edge **App**, **Installa questo sito come app**, e su iPhone **Condividi**, **Aggiungi alla schermata Home**.

## I tuoi dati {#data}

- Tutto resta sui tuoi Pi, in `/var/lib/dnspairwatch`. Nulla viene inviato all'autore o ad altri servizi, tranne ciò che attivi tu: avvisi, copie di backup altrove, syslog, MQTT, l'heartbeat e la vista centrale.
- Le misure sono conservate circa 13 mesi, meno di 20 MB per Pi.
- I conteggi delle query vengono letti dal database di Pi-hole senza modificarlo. Il servizio web può leggere quel solo file, le blocklist di Pi-hole per le ricerche, e nient'altro di Pi-hole.
- L'unico traffico che i Pi creano fuori dalla tua rete è una query di prova ogni 2 minuti e le prove di tre servizi DNS pubblici ogni 5 minuti. Contattano GitHub solo quando aggiorni la dashboard.
- Il browser chiede a GitHub, una volta per caricamento della pagina, se esiste una versione più recente, senza alcuna informazione su di te o sui tuoi Pi.
- Con i controlli di sicurezza attivi, ogni Pi scarica una volta al giorno da GitHub la lista dei Newly Registered Domains, circa 60 MB per 14 giorni, e ne tiene solo brevi impronte. Il controllo DHCP e il rilevamento delle presenze restano nella tua rete. La reputazione dei domini e la ricerca CVE della scansione inviano un nome, o nomi di prodotti e versioni, solo quando li usi.

@ Riferimento

## L'autocontrollo {#doctor}

Su qualsiasi Pi, esegui:

```
sudo dnspairwatch-doctor
```

Passa in rassegna tutto ciò di cui DNS Pair Watch ha bisogno e dice per ogni controllo ok, WARN o FAIL, con cosa fare. Controlla le impostazioni e se questo Pi vi compare, Pi-hole e il DNS locale, i servizi della dashboard, che la dashboard risponda in IPv4 e IPv6, misure e dettagli, l'accesso al database delle query, l'orologio, il certificato, la chiave di rilascio, gli admin e l'audit trail, lo spazio su disco, DNS e versione di ogni altro Pi, keepalived, nebula-sync e le copie di backup. Non cambia nulla. `--json` dà lo stesso per uno script, e il codice di uscita è 1 quando qualcosa è guasto. Eseguilo dopo l'installazione, dopo un aggiornamento e ogni volta che qualcosa non torna.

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

### Chrome non apre la dashboard

Scrivi l'indirizzo completo con `https://`. Con HTTPS i Pi non rispondono più in semplice HTTP.

### Un indirizzo IPv6 non si apre

Scrivilo tra parentesi quadre nel browser, per esempio `http://[fd00::10]:8099`. Un indirizzo link-local, che inizia con fe80, non si può usare.

## Aggiornare e rimuovere {#update}

Per aggiornare, premi **Aggiorna la dashboard** su ogni scheda quando esce una nuova versione, oppure esegui il nuovo `install.sh` su ogni Pi, uno dopo l'altro. Tutto ciò che hai impostato resta. Per rimuoverlo, esegui `sudo bash install.sh --uninstall`. Rimuove i servizi e i programmi, e una configurazione keepalived che ha creato. Cronologia e backup restano in `/var/lib/dnspairwatch` finché non elimini quella cartella.

Se DNS Pair Watch arriva dal repository apt, **Aggiorna la dashboard** lo aggiorna tramite apt, come il tuo solito `sudo apt upgrade`.

## Sostituire un Pi {#replace}

Quando un Pi si guasta o la sua scheda SD o il suo SSD cede, gli altri Pi del suo sito continuano a rispondere al DNS e il cruscotto lo mostra fuori servizio. Per mettere un sostituto al suo posto:

1. Installa Raspberry Pi OS sul nuovo hardware e dagli l'indirizzo del vecchio Pi, con una prenotazione nel router o un indirizzo fisso. Se riceve un indirizzo nuovo, cambialo poi nelle **Impostazioni** degli altri Pi.
2. Installa Pi-hole. Se nebula-sync gira sul Pi principale, porta liste, regole e impostazioni al suo prossimo passaggio. Altrimenti ripristina l'ultimo backup Teleporter, che si trova in `/var/lib/dnspairwatch/backups` sugli altri Pi e in ogni posto elencato sotto **Backup**.
3. Esegui l'installatore con le stesse risposte e la stessa password admin degli altri Pi. Poi accedi, apri **Utenti** e premi **Copia gli utenti di** un altro Pi **su ogni altro Pi**, così il nuovo Pi riceve utenti, password e accesso a due fattori degli altri.
4. Se HTTPS è attivo, il nuovo Pi ha creato una nuova autorità di certificazione. Rendila attendibile sui tuoi dispositivi, vedi [HTTPS](#https), e su ogni altro Pi esegui `sudo rm /var/lib/dnspairwatch/conf/peer_ca*.pem` perché imparino la nuova alla lettura successiva.
5. Se keepalived è stato configurato da DNS Pair Watch, esegui l'installatore con `DPW_FAILOVER=1` perché il nuovo Pi riprenda il suo posto nell'ordine.
6. Esegui `sudo dnspairwatch-doctor` su ogni Pi del sito, poi la **Prova di failover**.

La cronologia del vecchio Pi si perde con la sua scheda, a meno che tu non abbia una copia di `/var/lib/dnspairwatch`. Lo stesso vale per il suo audit trail, a meno che non andasse a un SIEM via syslog, ed è un buon motivo per attivare syslog.

## Accessibilità {#a11y}

La dashboard e questa guida puntano al livello AA delle WCAG 2.1 e 2.2, il livello richiesto agli enti pubblici europei. Ogni modifica viene controllata automaticamente con axe-core, in chiaro e in scuro e in ogni lingua, e il controllo fallisce a ogni risultato. Il testo ha contrasto sufficiente in entrambi i temi, ogni campo ha un'etichetta, un anello visibile mostra dove si trova la tastiera, un collegamento in cima porta direttamente alla dashboard, le sezioni pieghevoli sul telefono funzionano con la tastiera e con un lettore di schermo, la lingua della pagina segue la tua scelta, e il movimento si ferma quando il sistema chiede animazioni ridotte. I grafici hanno una breve descrizione, e i loro valori sono scritti nella legenda.

Un controllo automatico non trova tutto. Se qualcosa ti ostacola, apri una issue su GitHub e indica cosa usi, per esempio VoiceOver su un iPhone.

## Riferimento dei comandi {#commands}

| Comando | Cosa fa |
|---|---|
| `sudo dnspairwatch-doctor` | L'autocontrollo |
| `sudo bash install.sh` | Installa o aggiorna |
| `sudo bash install.sh --uninstall` | Rimuove DNS Pair Watch |
| `sudo /usr/local/bin/dnspairwatch-collect` | Prende una misura ora |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_failover.py check` | Mostra cosa farebbe la configurazione del failover |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py verify --full` | Controlla tutto l'audit trail, archivi compresi |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py unlock` | Toglie ogni blocco di accesso |
| `systemctl status dnspairwatch-web` | Mostra se la dashboard è in esecuzione |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_guard.py tick` | Esegue subito il controllo dei Pi e i controlli di rete |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_guard.py nrd force` | Scarica subito la lista dei Newly Registered Domains |

## Glossario {#glossary}

| Parola | Significato |
|---|---|
| Sede | Un luogo i cui Pi servono gli stessi dispositivi e si sostituiscono a vicenda. |
| Indirizzo condiviso | L'indirizzo che il router distribuisce come server DNS, detenuto da un solo Pi della sede alla volta. |
| keepalived | Il programma che sposta l'indirizzo condiviso tra i Pi. |
| Failover | Il passaggio dell'indirizzo condiviso a un altro Pi quando quello che lo detiene si guasta. |
| nebula-sync | Uno strumento separato che copia le impostazioni di Pi-hole da un Pi agli altri. |
| Gravity | Il database dei domini bloccati di Pi-hole, ricostruito dalle blocklist. |
| Teleporter | Il backup della configurazione proprio di Pi-hole. |
| Audit trail | La registrazione di tutto ciò che è stato fatto su un Pi, ogni voce legata alla precedente. |
| Nome canary | Un nome che nulla di legittimo chiede, quindi ogni query per esso mostra che qualcuno sta curiosando. |
| Quarantine | Un gruppo Pi-hole in cui un dispositivo ha ogni nome bloccato tranne una breve allowlist. |
| Newly Registered Domains | Domini registrati nelle ultime settimane, dove vivono soprattutto phishing e malware. |
| MITRE ATT&CK | Un catalogo pubblico di tecniche di attacco, usato dai SIEM per ordinare i rilevamenti. |
| SIEM | Un sistema che raccoglie eventi di sicurezza da molte fonti, come Wazuh, Splunk o Sentinel. |

## Licenza e supporto {#licence}

DNS Pair Watch è © 2026 John Zeppos e rilasciato con licenza MIT. Puoi usarlo, copiarlo, modificarlo e condividerlo, anche a fini commerciali, purché la nota di copyright e la licenza lo accompagnino. È fornito senza alcuna garanzia. È stato scritto con l'aiuto dell'IA secondo il progetto e sotto la direzione di John Zeppos.

Pi-hole è un marchio registrato di Pi-hole LLC. Questo progetto non è affiliato né approvato da Pi-hole LLC. Se DNS Pair Watch ti è utile, valuta di sostenere anche Pi-hole.

Domande, idee e segnalazioni di errori sono benvenute sulla [pagina del progetto su GitHub](https://github.com/JZep2025/DNS-Pair-Watch). Puoi sostenere il lavoro futuro su [buymeacoffee.com/jzeppos](https://buymeacoffee.com/jzeppos).
