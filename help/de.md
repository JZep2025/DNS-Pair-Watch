# Hilfe, DNS Pair Watch

@ Erste Schritte

## Was DNS Pair Watch ist {#what}

DNS Pair Watch ist ein Dashboard für alle, die Pi-hole auf mehr als einem Gerät betreiben, damit DNS weiterläuft, wenn eines davon ausfällt. Die meisten betreiben zu Hause ein Paar, einen Haupt-Pi und einen Backup-Pi. Manche betreiben drei oder mehr, oder Pis an mehreren Orten, etwa zu Hause und im Büro. DNS Pair Watch läuft auf jedem dieser Pis und zeigt sie nebeneinander. So sehen Sie auf einen Blick, ob jeder antwortet, ob alle dasselbe sperren, wie warm sie laufen und ob Updates anstehen.

Es erledigt auch die Routinearbeit, immer nur auf einem Pi und nur, solange ein anderer Pi DNS beantwortet: Blocklists aktualisieren, Pi-hole aktualisieren, Systemupdates installieren, neu starten, Backups erstellen und anderswohin kopieren. Und es liefert den Nachweis, dass Ihr DNS ausfallsicher ist: eine Failover-Übung, die die Übergabe misst, einen monatlichen Verfügbarkeitsbericht und einen Audit-Trail, der zeigt, wer was getan hat.

Es ist ein unabhängiges Projekt. Es wird nicht von Pi-hole LLC erstellt, empfohlen oder unterstützt und arbeitet neben Pi-hole, ohne etwas an Pi-hole zu ändern.

### So funktioniert es

Jeder Pi hat seine eigene Kopie, und jede Kopie misst nur sich selbst. Die Seite, die Sie öffnen, fragt jeden Pi nach seinen Messwerten und stellt sie zusammen. Deshalb können Sie das Dashboard von jedem Pi oder über die gemeinsame Adresse öffnen und sehen trotzdem alle.

| Teil | Was er tut |
|---|---|
| Messung | Alle 2 Minuten Temperatur, eine Testabfrage, Drosselung, wartende Updates, Lüfter, Strom und ob der Pi die gemeinsame Adresse hält. |
| Details | Alle 5 Minuten Hardware, Versionen, DNS-Server, Blocklists, Speicherzustand, keepalived und nebula-sync, dazu Tests von drei öffentlichen DNS-Diensten (Quad9, Google und Cloudflare). |
| Webserver | Liefert die Seite und den Verlauf auf Port 8099, über IPv4 und IPv6. Er läuft als Benutzer `nobody` ohne Rechte. |
| Aufgabendienste | Kleine Systemdienste, die die Aufgaben ausführen, die Sie auf der Seite starten, nachdem der Webserver geprüft hat, dass Sie das dürfen. |
| Nächtliches Backup | Ein Teleporter-Backup der Pi-hole-Konfiguration um 03:30, auf dem Pi aufbewahrt und an die gewählten Ziele kopiert. |

Der Webserver führt nie selbst etwas als Administrator aus. Er legt eine Anfrage in einen Ordner, und ein Systemdienst, der nur dafür da ist, nimmt sie auf. So bleibt der Teil, der zum Netzwerk zeigt, so klein und machtlos wie möglich.

## Was Sie brauchen {#need}

- Zwei oder mehr Rechner mit Pi-hole Version 6, bis zu acht. Ein Rechner geht auch, dann kann ihn aber nichts vertreten.
- Raspberry Pi OS, Debian oder Ubuntu in einer Version, die noch Updates bekommt, mit systemd und Python 3.9 oder neuer. Pi-hole läuft auch auf Systemen wie Fedora oder Alpine, die DNS Pair Watch nicht unterstützt.
- Pi-hole direkt installiert oder in einem Docker-Container. Das Installationsprogramm findet den Container, oder Sie nennen ihn mit `DPW_PIHOLE_CONTAINER`.
- Eine feste Adresse für jeden Pi, IPv4 oder IPv6.
- Optionale Extras, die das Dashboard zeigt, wenn es sie findet: eine gemeinsame Adresse mit keepalived, nebula-sync zum Kopieren der Einstellungen zwischen den Pis, dnscrypt-proxy für verschlüsseltes DNS, eine NVMe-SSD und ein Lüfter. Eine Zeile für etwas, das Sie nicht haben, zeigt einen Strich.

### Hardware

| Teil | Minimum | Empfohlen |
|---|---|---|
| Platine | Raspberry Pi 3 B oder Zero 2 W, oder ein beliebiger 64-Bit-Rechner mit Debian oder Ubuntu | Raspberry Pi 4 mit 2 GB oder mehr, oder Raspberry Pi 5 |
| Arbeitsspeicher | 1 GB | 2 GB, und 4 GB für ein Büronetz oder eine Zentralansicht vieler Installationen |
| Speicher | eine 8-GB-SD-Karte mit 4 GB frei | eine NVMe- oder USB-SSD, oder eine High-Endurance-A2-SD-Karte mit 32 GB |
| Netzwerk | WLAN | Ethernet-Kabel |
| Strom | das offizielle Netzteil | das offizielle Netzteil, jeder Pi an seiner eigenen Steckdose, und eine kleine USV für den Router und einen Pi |

DNS Pair Watch selbst ist leicht: Sein Webdienst braucht etwa 30 MB Arbeitsspeicher, eine Messung kostet alle zwei Minuten ein paar Sekunden Rechenzeit, und Verlauf, Backups und Audit-Trail bleiben in einem Jahr deutlich unter 300 MB. Pi-hole allein verlangt 512 MB Arbeitsspeicher und 2 GB freien Platz. Am schwersten ist die Prüfung auf verdächtigen Verkehr, die alle zehn Minuten die Queries eines Tages liest. Bei 200'000 Queries am Tag dauerte sie auf einem kleinen x86-Rechner etwa 4 Sekunden. Rechnen Sie auf einem Pi 3 mit einem Mehrfachen davon und nehmen Sie für ein belebtes Netz lieber einen Pi 4 oder Pi 5.

Manche Messwerte gibt es nur auf mancher Hardware. Ein Pi 5 misst seine Eingangsspannung und Leistungsaufnahme, ein Pi 4 kann das nicht. SD-Karten haben keinen Temperatursensor.

## Installieren {#install}

Kopieren Sie `install.sh` auf jeden Pi und führen Sie es dort aus. Es fragt nach den Adressen der ersten beiden Pis und der gemeinsamen Adresse. Geben Sie auf jedem Pi dieselben Antworten und dasselbe admin-Passwort.

```
sudo DPW_PASSWORD='a-strong-password' bash install.sh
```

Sie können alles im Voraus angeben, was sich für ein Skript oder einen zweiten Lauf eignet:

```
sudo DPW_PASSWORD='a-strong-password' \
     DPW_PI1_NAME='pi-hole' DPW_PI1_ROLE='Master' DPW_PI1_IP='192.168.1.10' \
     DPW_PI2_NAME='pi-backup' DPW_PI2_ROLE='Backup' DPW_PI2_IP='192.168.1.11' \
     DPW_SHARED_IP='192.168.1.12' bash install.sh
```

| Option | Bedeutung |
|---|---|
| `DPW_ADMIN` | Der Benutzername des ersten admins, admin, wenn Sie keinen anderen wählen. |
| `DPW_PASSWORD` | Das Passwort dieses admins, mindestens 8 Zeichen. Ohne diese Option fragt die erste Installation danach. |
| `DPW_PI1_*`, `DPW_PI2_*` | Name, Rolle und Adresse des ersten und zweiten Pi. Weitere Pis fügen Sie später in den Einstellungen hinzu. |
| `DPW_SHARED_IP` | Die gemeinsame Adresse des ersten Standorts, oder weglassen, wenn Sie keine nutzen. |
| `DPW_PORT` | Der Port, 8099, wenn Sie keinen anderen wählen. |
| `DPW_HTTPS=1` | Startet mit eingeschaltetem HTTPS. |
| `DPW_CERT`, `DPW_KEY` | Ihr eigenes Zertifikat und Ihr Schlüssel statt eines vom Pi erstellten. |
| `DPW_FAILOVER=1` | Richtet zusätzlich das Failover mit keepalived ein, siehe [Failover mit keepalived](#failover). |
| `DPW_FAILOVER_REPLACE=1` | Ersetzt eine keepalived-Einrichtung, die Sie selbst gemacht haben. Eine Kopie davon bleibt erhalten. |
| `DPW_LOG2RAM=1` | Hält die Systemprotokolle im Arbeitsspeicher, um eine SD-Karte zu schonen. Braucht danach einen Neustart. |
| `DPW_PIHOLE_CONTAINER` | Der Docker-Container, in dem Pi-hole läuft, wenn das Installationsprogramm nicht selbst suchen soll. |
| `DPW_PIN` | Die gemeinsame PIN von Version 22 und früher, weiterhin als admin-Passwort akzeptiert. |

Am Ende zeigt das Installationsprogramm die Adresse des Dashboards, zum Beispiel `http://192.168.1.10:8099`. Ein erneuter Lauf behält Einstellungen, Benutzer, Audit-Trail, Verlauf und Backups.

### Mehr als zwei Pis und mehr als ein Ort

Installieren Sie DNS Pair Watch auf jedem Pi mit demselben admin-Passwort. Öffnen Sie dann **Einstellungen**, drücken Sie für jeden weiteren Pi **Pi hinzufügen**, geben Sie seine Adresse und seinen Standort an und speichern Sie auf jedem Pi. Melden Sie sich ab und wieder an, damit Sie auch auf den neuen Pis angemeldet sind, und speichern Sie noch einmal, damit sie dieselben Einstellungen erhalten.

Ein Standort ist ein Ort, dessen Pis dieselben Geräte bedienen, meist ein Zuhause oder ein Büro. Pis am selben Standort vertreten einander: Eine Aufgabe, die DNS auf einem von ihnen unterbricht, startet nur, während ein anderer Pi dieses Standorts antwortet. Jeder Standort kann seine eigene gemeinsame Adresse haben.

### Installation aus dem apt-Repository

DNS Pair Watch gibt es auch als Debian-Paket in einem signierten apt-Repository. Updates kommen dann mit Ihren normalen Systemupdates, und apt prüft die Signatur jedes Pakets.

```
curl -fsSL https://raw.githubusercontent.com/JZep2025/DNS-Pair-Watch/apt/dnspairwatch-archive-keyring.gpg | sudo tee /usr/share/keyrings/dnspairwatch.gpg > /dev/null
echo "deb [signed-by=/usr/share/keyrings/dnspairwatch.gpg] https://raw.githubusercontent.com/JZep2025/DNS-Pair-Watch/apt ./" | sudo tee /etc/apt/sources.list.d/dnspairwatch.list
sudo apt update && sudo apt install dnspairwatch
sudo dnspairwatch-setup
```

`dnspairwatch-setup` stellt dieselben Fragen wie `install.sh` und kennt dieselben Optionen. Ein Pi, auf dem DNS Pair Watch schon läuft, wird beim Eintreffen des Pakets an Ort und Stelle aktualisiert. Das Repository enthält genau das Installationsprogramm, das der Release-Schlüssel signiert hat, beide Wege installieren also dasselbe. `sudo apt remove dnspairwatch` entfernt es und behält Ihren Verlauf, `sudo apt purge dnspairwatch` löscht auch diesen.

## Erste Schritte nach der Installation {#first}

1. Öffnen Sie das Dashboard und drücken Sie im Menü links **Anmelden**. Nach einem Update von Version 22 oder früher melden Sie sich als admin mit der alten PIN an und wählen ein Passwort.
2. Öffnen Sie **Einstellungen**, prüfen Sie Namen, Rollen, Adressen und Standorte und speichern Sie auf jedem Pi.
3. Schalten Sie unter **Mein Konto** die Zwei-Faktor-Anmeldung ein.
4. Wenn Sie HTTPS nutzen, vertrauen Sie der Zertifizierungsstelle jedes Pi einmal auf jedem Gerät, siehe [HTTPS](#https).
5. Richten Sie unter **Warnungen** mindestens einen Kanal ein und senden Sie einen Test.
6. Fügen Sie unter **Backups** ein Ziel hinzu, das nicht die eigene Platte des Pi ist.
7. Führen Sie auf jedem Pi die Selbstprüfung aus: `sudo dnspairwatch-doctor`. Sie sollte ohne Fehler enden.

@ Im Alltag

## Das Dashboard lesen {#read}

### Das Menü links

Oben: der Name, die Version und ihr Datum, dann jeder Pi mit seiner Laufzeit, ob die Listen gleich sind und wann nebula-sync zuletzt lief. Darunter die Funktionen, die Sprache und das Farbschema. Auf einem Telefon klappt das Menü in die Schaltfläche **Menü** zusammen.

### Die obere Leiste

**Bedient das Netzwerk** zeigt für jeden Standort, welcher Pi die gemeinsame Adresse hält. Es warnt, wenn mehrere Pis sie beanspruchen oder keiner sie hält. **Einstellungen auf jedem Pi** vergleicht Blocklists, Erlauben- und Sperrregeln, Gruppen, lokale DNS-Einträge und DNS-Server aller Pis. Wenn sie sich unterscheiden, listet **zeigen** jeden Eintrag, den nur manche Pis haben. **Synchronisierung** zeigt, wann nebula-sync die Einstellungen zuletzt kopiert hat.

### Die Karten

Jeder Pi hat eine Karte, und alle Karten zeigen dieselben Zeilen in derselben Reihenfolge, damit Sie quer lesen können. Bei mehr als einem Standort sind die Karten unter dem Namen ihres Standorts gruppiert. Der Punkt neben dem Namen ist grün, wenn DNS antwortet, rot, wenn nicht, und grau, wenn der Pi nicht erreichbar ist oder seit 5 Minuten nichts gesendet hat.

| Abschnitt | Was Sie sehen |
|---|---|
| Status | Ob DNS antwortet, und der Anteil beantworteter Prüfungen im Zeitraum § Die letzte Failover-Übung und der Zustand von keepalived § Antwortzeit, Laufzeit und die letzte Messung |
| Updates | Pi-hole-Versionen und wartende Upgrades § nebula-sync, Systempakete und Docker-Container § Das Wartungsfenster, die letzte Aufgabe und die Aufgabenschaltflächen |
| Temperaturen, Strom und Kühlung | Prozessor- und SSD-Temperatur, Drosselung § Lüfter, Eingangsspannung und Leistungsaufnahme auf einem Pi 5, verbrauchte Energie |
| Netzwerk, DNS-Server | Ethernet-Verbindung und Stromquelle § Wohin Pi-hole seine Fragen sendet § dnscrypt-proxy mit jedem verschlüsselten Server, seiner Antwortzeit und dem schnellsten |
| Blocklists, Queries | Gesperrte Domains und die letzte Gravity-Aktualisierung § Queries und der gesperrte Anteil im Zeitraum, alle 15 Sekunden live gezählt § Meistgesperrte Domains und aktivste Geräte |
| Speicherzustand, Backups | Schreibvorgänge und Fehler der SD-Karte, Verschleiss und Fehler der SSD § Das letzte Konfigurations-Backup, wohin es kopiert wurde, Herunterladen und Jetzt sichern |
| Hardware, Peripheriegeräte | Modell, Platine, Prozessor, Speicher, Firmware, Datenträger und Betriebssystem § USB- und PCIe-Geräte, HAT, Bildschirme, Kameras, WLAN, Bluetooth und Netzwerkanschlüsse |

### Auf dem Telefon

Auf einem schmalen Bildschirm beginnt die Seite mit einer Zeile pro Pi: der Punkt, ob DNS antwortet, die Temperatur und ob Updates warten. Tippen Sie auf eine Zeile, um zu ihrer Karte zu springen. Die Abschnitte der Karten sind unter ihren Titeln zusammengeklappt, ein Tipp auf einen Titel öffnet oder schliesst ihn. Die Seite merkt sich, welche Abschnitte Sie geöffnet haben. Die Zeitraum-Schaltflächen stehen in einer Zeile, die seitlich scrollt.

### Diagramme

Wählen Sie oben einen Zeitraum von 6 Stunden bis zu einem Jahr, oder wählen Sie eigene Daten. Zeiträume über 8 Tage zeigen Stundenmittel, und der höchste Wert in jeder Legende ist trotzdem der echte Spitzenwert. Fahren Sie mit dem Zeiger über ein Diagramm, um genaue Werte zu lesen.

- **Queries im Zeitverlauf** zeigt die Queries aller Pis zusammen pro Stunde, bei längeren Zeiträumen pro Tag, mit dem gesperrten Anteil.
- **Temperatur** zeigt jeden Pi mit der Warn- und der Alarmlinie.
- **DNS-Antworten** zeigt pro Pi einen grünen, roten oder grauen Streifen. Grau heisst keine Daten, meist weil der Pi aus war oder neu startete.
- **Antwortzeit** zeigt für jeden Pi, wie lange er für einen Namen braucht, den er noch nie gesehen hat.
- **Öffentliche DNS-Dienste** zeigt Quad9, Google und Cloudflare von Ihrer Leitung aus getestet, verschlüsselt und über den normalen Port 53. Rote Markierungen unten sind Tests ohne Antwort. Antworten die verschlüsselten Tests und scheitern die Tests auf Port 53, sperrt etwas auf Ihrer Leitung normales DNS.

### Laute Geräte, Ereignisse und das Tab-Symbol

**Laute Geräte in diesem Zeitraum** listet jedes Gerät, das hunderte Male am Tag nach demselben gesperrten Namen fragt, und jedes Gerät, das jede Adresse Ihres Netzwerks nach Namen abfragt, wie es ein Netzwerkscanner tut. Jede Zeile sagt, was es meist verursacht und was zu tun ist. Klicken Sie auf ein Gerät, um die Namen zu sehen, nach denen es am häufigsten fragt.

Die Tabelle unten listet Ausfälle, Lücken, Neustarts und Failovers im Zeitraum. Der Browser-Tab zeigt einen Punkt pro Pi in den Farben der Karten, und sein Titel zählt die Pis, die Aufmerksamkeit brauchen.

## Aufgaben und ihre Schutzmechanismen {#tasks}

Jede Aufgabe, die DNS unterbrechen kann, startet nur, wenn ein anderer Pi desselben Standorts DNS beantwortet, und an einem Standort läuft immer nur eine Aufgabe. Die einspringenden Pis werden den Einstellungen auf dem Pi selbst entnommen, so kann eine Webseite die Prüfung nicht anderswohin lenken. Bediener und admins dürfen Aufgaben starten, Betrachter nicht.

| Schaltfläche | Was passiert | Schutzmechanismen |
|---|---|---|
| Aktualisieren | Eine frische Messung dieses Pi. | Keine Anmeldung nötig § Höchstens alle 15 Sekunden |
| Gravity jetzt aktualisieren | Lädt die Blocklists neu. DNS arbeitet weiter. | Nicht innert 5 Minuten nach der letzten Aktualisierung § Nicht, während eine andere Aufgabe läuft |
| Pi-hole aktualisieren | Führt `pihole -up` aus. DNS auf diesem Pi stoppt für ein bis zwei Minuten. | Ein anderer Pi des Standorts beantwortet DNS § Prüft DNS danach erneut |
| Nach Updates suchen | Aktualisiert die Paketlisten, installiert nichts. | Dieselben Prüfungen |
| Systemupdates installieren | Ein vollständiges Systemupgrade, das Ihre Konfigurationsdateien behält. | Ein anderer Pi des Standorts beantwortet DNS § Sagt, wenn ein Neustart nötig ist |
| Boot-Firmware aktualisieren | Schreibt auf einem Pi 4 oder Pi 5 neuere Boot-Firmware bei einem Neustart. Nur sichtbar, wenn es ein Update gibt. | Ein anderer Pi des Standorts beantwortet DNS § Während dieses Neustarts nicht den Strom trennen |
| Container aktualisieren | Lädt neuere Images für jeden Docker-Compose-Container und startet die geänderten neu. | Ein anderer Pi des Standorts beantwortet DNS § Prüft DNS danach erneut |
| Jetzt synchronisieren | Kopiert auf dem Pi mit nebula-sync sofort Einstellungen, Listen und lokale DNS-Einträge auf die anderen Pis. | Wartet, bis nebula-sync Erfolg meldet § Prüft danach, dass jeder andere Pi des Standorts antwortet |
| Failover-Übung | Misst auf dem Pi, der die gemeinsame Adresse hält, die Übergabe, siehe [Ausfallsicherheit belegen](#proof). | keepalived wird immer fortgesetzt |
| Dashboard aktualisieren | Installiert die neueste Version von DNS Pair Watch von GitHub und behält alles, was Sie eingestellt haben. | Installiert nur eine mit dem Versionsschlüssel signierte Version § DNS ist nicht betroffen |
| Proxy-Server, Anwenden | Wählt, welche verschlüsselten Server dnscrypt-proxy nutzen darf. | Stellt die vorherige Liste wieder her, wenn DNS danach nicht antwortet |
| Neu starten | Startet den Pi neu. Er ist etwa eine Minute offline. | Ein anderer Pi des Standorts beantwortet DNS |
| Jetzt sichern, Herunterladen | Erstellt ein Teleporter-Backup oder lädt eines der letzten 14 herunter. | Backups sind nur für das Dashboard lesbar |

Aktualisieren Sie einen Pi, warten Sie, bis seine Karte erledigt zeigt, und aktualisieren Sie erst dann den nächsten. Die Seite lehnt eine zweite Aufgabe ab, solange eine läuft. Ein Pi, der allein an seinem Standort ist, kann weiterhin Backups erstellen und das Dashboard aktualisieren, Aufgaben, die DNS unterbrechen, warten aber, bis er einen Partner hat. Die Schaltfläche **Pi-hole** auf jeder Karte öffnet die Pi-hole-Weboberfläche dieses Pi. **Terminal** öffnet das Terminal Ihres Computers mit `ssh` zu diesem Pi, mit dem SSH-Benutzer aus den Einstellungen.

Sind Sie beim Drücken eines Aufgabenknopfs nicht angemeldet, öffnet sich die Anmeldung und sagt, welche Aufgabe wartet. Die Aufgabe startet, sobald Sie angemeldet sind, und eine Meldung oben auf der Seite bestätigt den Start.

## Einen Namen nachschlagen, erlauben und sperren {#lookup}

Geben Sie unter **Namen nachschlagen** einen Namen wie example.com ein und drücken Sie **Nachschlagen**. Jeder Pi antwortet dann für sich: ob er den Namen sperrt oder beantwortet, wie lange das dauerte, und welche seiner Blocklists, Allowlists und eigenen Regeln den Namen enthalten, Regex-Regeln eingeschlossen. Ein Unterschied zwischen den Pis fällt sofort auf, etwa wenn nur einer eine Regel hat.

Ein Bediener oder admin sieht unter der Antwort Schaltflächen. **Auf jedem Pi erlauben** und **Auf jedem Pi sperren** fügen den Namen mit den eigenen Befehlen von Pi-hole, `pihole allow` und `pihole deny`, auf jedem Pi hinzu. Hat ein Pi bereits eine solche Regel, entfernt eine Schaltfläche sie wieder auf jedem Pi. Pi-hole lädt seine Listen neu, ohne DNS zu stoppen, daher klappt das auch auf einem Pi, der allein an seinem Standort ist, und jede Änderung steht im Audit-Trail. Unter **Laute Geräte** trägt **nachschlagen** neben einem gesperrten Namen diesen Namen für Sie ein.

## Verdächtiger Verkehr {#threats}

Unter den lauten Geräten listet **Verdächtiger Verkehr in diesem Zeitraum** Geräte, deren DNS-Fragen einem von vier Mustern gleichen.

- **Maschinell erzeugte Namen.** Schadsoftware auf der Suche nach ihrem Steuerserver probiert jeden Tag viele zufällig wirkende Namen aus, von denen die meisten nicht existieren. Ein Gerät erscheint, wenn es an einem Tag mindestens zehn solche Namen abgefragt hat und die meisten als nicht existierend zurückkamen.
- **Mögliches DNS-Tunneling.** Daten können ein Netz versteckt in DNS-Fragen verlassen, als Strom langer, zufälliger und immer anderer Namen unter einer Domain, oft mit Fragen nach TXT-Einträgen. Ein Gerät erscheint, wenn es viele solche Namen unter einer Domain gesendet hat.
- **Newly Registered Domain.** Eine in den letzten Wochen registrierte Domain. Siehe [Sicherheit](#security).
- **Regelmässige Meldung.** Derselbe ungewöhnliche Name, nach strengem Takt abgefragt. Wird nur gezeigt, nie gemeldet.

Virenschutz, Mailfilter, Content Delivery Networks und Rückwärtsabfragen tun Ähnliches absichtlich und sind ausgenommen. Ein Fund ist einen Blick wert, kein Urteil: Öffnen Sie das Gerät, um alles zu sehen, was es abgefragt hat, und schlagen Sie den Namen nach. Wissen Sie, dass eine Domain harmlos ist, drückt ein Admin **Ignorieren**, und jeder Pi lässt sie von da an aus. **wieder beobachten** macht das rückgängig.

Eine Warnung kann kommen, wenn ein Gerät verdächtigen Verkehr zeigt, einmal pro Gerät und Muster im Monat. In Home Assistant ist die Zahl der Funde des letzten Tages ein Sensor.

Jeder Befund zeigt seine MITRE-ATT&CK-Technik. **Quarantine** neben einem Befund setzt das Gerät auf jedem Pi in Quarantine.

## Sprache und Farben {#language}

Das Dashboard und diese Hilfe gibt es auf Englisch, Deutsch, Französisch, Italienisch, Spanisch und Griechisch, und jede Sprache hat ihre eigene Hilfeseite. Wählen Sie die Sprache unten im Menü, jeder Browser merkt sich seine Wahl. Beim ersten Mal folgt die Seite der Sprache Ihres Browsers. Datum, Zahlen und Dauer folgen der Sprache. Namen, Domains und Adressen, die von den Pis kommen, bleiben, wie sie sind. Hell, Dunkel oder System legt die Farben fest.

@ Verwaltung

## Einstellungen {#settings}

Öffnen Sie **Einstellungen** im Menü. Speichern braucht einen admin. Jeder Pi hat seine eigene Kopie der Einstellungen, speichern Sie also auf jedem Pi.

| Einstellung | Wofür sie ist |
|---|---|
| Name | Wie der Pi auf seiner Karte und in den Diagrammen heisst. |
| Rolle | Eine kurze Bezeichnung wie Master oder Backup, für Legenden, Schaltflächen und die Ereignistabelle. |
| Adresse | Die feste IPv4- oder IPv6-Adresse des Pi. IPv6-Adressen schreiben Sie wie üblich, zum Beispiel `fd00::10`. |
| DNS-Name | Nur für ein Let's-Encrypt-Zertifikat: ein vollständiger Name wie pihole.example.org, siehe [HTTPS](#https). |
| SSH-Benutzer | Der Benutzer für die Schaltfläche Terminal, zum Beispiel `pi`. |
| Standort | Der Ort, zu dem der Pi gehört. Pis am selben Standort vertreten einander. |
| Gemeinsame Adresse | Eine pro Standort: die keepalived-Adresse, die Ihr Router als DNS-Server verteilt und die zu einem anderen Pi des Standorts wechselt, wenn einer ausfällt. Leer lassen, wenn Sie keine nutzen. |
| Warn- und Alarmtemperatur | Ab der Warntemperatur erscheinen Werte rot. Der Alarm ist eine Linie im Diagramm und die Schwelle für Warnungen. Ein Pi drosselt sich bei 80 °C. |
| Port und HTTPS | Wo das Dashboard lauscht und ob es verschlüsselt. Eine Änderung startet das Dashboard neu, und die Seite wechselt zur neuen Adresse. |
| Jeder muss sich anmelden | Verbirgt das Dashboard vor allen, die nicht angemeldet sind. |

**Pi hinzufügen** fügt einen Pi hinzu, bis zu acht, und **Diesen Pi entfernen** entfernt einen. Ein neuer Standortname erhält sofort sein eigenes Feld für die gemeinsame Adresse.

## Benutzer, Rollen und Zwei-Faktor-Anmeldung {#users}

Wer etwas ändert, meldet sich mit eigenem Namen an, damit der Audit-Trail zeigt, wer was getan hat. **Anmelden** meldet Sie für 12 Stunden auf jedem Pi an. Die Sitzung liegt in diesem Browser und wird mit jeder Anfrage gesendet, nie als Cookie, so kann keine andere Website in Ihrem Namen handeln.

| Rolle | Darf |
|---|---|
| Betrachter | Das Dashboard sehen |
| Bediener | Alles, was ein Betrachter darf § Aufgaben ausführen, einen Pi neu starten, synchronisieren, Backups erstellen und herunterladen |
| admin | Alles, was ein Bediener darf § Einstellungen und Zertifikate ändern § Benutzer, Warnungen, Backups, Wartung und Integrationen verwalten § Den Audit-Trail lesen und exportieren |

Ein admin verwaltet Benutzer unter **Benutzer**. Jede Änderung wird auf jedem Pi gespeichert. Es gibt immer mindestens einen admin, und niemand kann sich selbst entfernen. Passwörter brauchen mindestens 8 Zeichen und werden nur als gesalzene PBKDF2-Hashes gespeichert. Fünf falsche Passwörter sperren diesen Benutzer für 15 Minuten, zehn von einer Adresse sperren diese Adresse. Ein admin kann eine Sperre unter **Benutzer** aufheben.

### Zwei-Faktor-Anmeldung

Unter **Mein Konto** kann jeder sein Passwort um einen Code aus einer Authenticator-App ergänzen: Microsoft Authenticator, Google Authenticator, 1Password und jede App, die sechsstellige Codes zeigt. Drücken Sie **Zwei-Faktor-Anmeldung einrichten**, wählen Sie dann in Microsoft Authenticator **Konto hinzufügen**, **Anderes Konto** und scannen Sie den Code, oder wählen Sie **Code manuell eingeben** und tippen Sie den Schlüssel ein. Geben Sie den Code ein, den die App zeigt, um sie einzuschalten.

Die Seite zeigt dann einmalig acht Wiederherstellungscodes. Bewahren Sie sie sicher auf: Jeder meldet Sie einmal statt eines Codes an, falls Sie Ihr Telefon verlieren. Ein Code aus der App gilt einmal und etwa eine Minute, die Uhren der Pis müssen also stimmen. Ein admin kann die Zwei-Faktor-Anmeldung für jemanden unter **Benutzer** ausschalten.

### Passwort vergessen oder gesperrt

Setzen Sie auf dem Pi ein neues admin-Passwort und heben Sie jede Sperre auf, dann dasselbe auf den anderen Pis:

```
sudo DPW_PASSWORD='a-new-password' python3 /usr/local/lib/dnspairwatch/dpw_sec.py set-user admin admin
sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py unlock
sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py mfa-off admin
```

### Dieselben Benutzer auf jedem Pi

Jede Änderung an einem Benutzer geht an jeden Pi, bei dem Sie angemeldet sind. Das Feld **Benutzer** vergleicht ausserdem einen Fingerabdruck der Benutzer, Passwörter, Rollen und Zwei-Faktor-Einstellungen jedes Pi. Weichen sie ab, etwa nachdem ein neuer oder ersetzter Pi mit eigenem Admin-Passwort installiert wurde, sagt das Feld es und bietet an, **die Benutzer** des ersten Pi **auf jeden anderen Pi zu kopieren**. Melden Sie sich zuerst auf dem neuen Pi mit dem Passwort aus seiner Installation an und drücken Sie dann den Knopf. Die Kopie enthält die Passwort-Hashes und Zwei-Faktor-Geheimnisse, so meldet sich jeder überall an wie zuvor. Benutzer, die nur auf dem anderen Pi existierten, werden dort entfernt und abgemeldet. Die Kopie wird abgelehnt, wenn ein Pi danach keinen Admin hätte oder Ihnen die eigene Admin-Rolle genommen würde.

## Warnungen {#alerts}

Ein admin richtet Warnungen unter **Warnungen** ein und speichert sie auf jedem Pi. Jeder Pi prüft einmal pro Minute, ob DNS auf ihm selbst und auf jedem anderen Pi antwortet, ob er heisser als die Alarmlinie ist, ob die gemeinsame Adresse zu ihm gewechselt ist, ob nebula-sync fehlgeschlagen ist, ob sein Speicher Verschleiss oder Fehler meldet, ob ein Wartungsfenster fehlgeschlagen ist und ob ein Zertifikat innert drei Wochen abläuft. Weil jeder Pi die anderen überwacht, kommt eine Warnung auch, wenn ein Pi ganz ausgefallen ist, und nur ein Pi sendet sie: der erste in der Liste, der noch antwortet.

Ein Problem erhält eine Nachricht, alle paar Stunden eine Erinnerung, solange es dauert, und eine Entwarnung, wenn es vorbei ist. Eine Ruhezeit und eine Obergrenze pro Stunde verhindern, dass eine schlechte Stunde Ihr Telefon überflutet. **Test senden** prüft die gespeicherten Kanäle.

Zwei weitere Optionen: eine Warnung, wenn die Blocklists von Pi-hole über eine Woche nicht aktualisiert wurden, was meist heisst, dass das wöchentliche Update scheitert, und jeden Montagmorgen eine Zusammenfassung, in der jeder Pi sagt, wie seine Woche verlief: beantwortetes DNS, Queries und gesperrter Anteil, der wärmste Moment, wartende Updates, sein letztes Backup, seinen Audit-Trail und ob die anderen Pis antworten.

Die Sicherheitsprüfungen bringen eigene Warnungen mit, jede mit eigenem Schalter: Etwas ändert sich auf einem Pi selbst, DHCP oder der Router verteilt einen anderen DNS-Server, ein neues Gerät beginnt die Pis zu nutzen, ein Gerät fragt die Pis nicht mehr, nach einem Canary-Namen wird gefragt, eine Newly Registered Domain wird genutzt (standardmässig aus) und ein Vulnerability Scan ist fertig. Siehe [Sicherheit](#security).

| Kanal | So richten Sie ihn ein |
|---|---|
| ntfy | Installieren Sie die ntfy-App und abonnieren Sie ein schwer zu erratendes Thema § Geben Sie hier dasselbe Thema ein, der Server bleibt https://ntfy.sh, wenn Sie keinen eigenen betreiben |
| Telegram | Schreiben Sie @BotFather, senden Sie /newbot und kopieren Sie das Token § Senden Sie Ihrem Bot eine Nachricht, öffnen Sie https://api.telegram.org/bot<token>/getUpdates und kopieren Sie die Chat-ID |
| E-Mail | Jedes Postfach mit SMTP, zum Beispiel smtp.office365.com, Port 587 mit STARTTLS § Viele Anbieter verlangen ein App-Passwort |
| WhatsApp | Nutzt CallMeBot, ein kostenloses Gateway für den privaten Gebrauch § Fügen Sie +34 644 66 32 62 zu Ihren Kontakten hinzu und senden Sie: I allow callmebot to send me messages § Geben Sie den API-Schlüssel aus der Antwort und Ihre Nummer mit Ländervorwahl ein |

Tokens, Passwörter und Schlüssel bleiben auf den Pis und erscheinen auf der Seite als Sterne. Jede gesendete Warnung und jeder Fehlschlag steht im Audit-Trail.

### Weitere Kanäle

| Kanal | So richten Sie ihn ein |
|---|---|
| Viber | Die Bot-Schnittstelle von Viber braucht einen eigenen Bot, den Viber auf Anfrage freigibt § Viber verlangt für Bots, die seit Februar 2024 erstellt wurden, eine monatliche Gebühr § Tragen Sie das Token des Bots und Ihre Viber-Benutzer-ID ein, die der Bot erhält, wenn Sie ihm zum ersten Mal schreiben |
| Slack | Erstellen Sie in Slack eine App mit Incoming Webhooks für den Kanal § Fügen Sie die Webhook-Adresse ein, sie beginnt mit https://hooks.slack.com |
| Microsoft Teams | Öffnen Sie im Kanal Workflows und fügen Sie die Vorlage Post to a channel when a webhook request is received hinzu § Fügen Sie die Adresse ein, die sie Ihnen gibt § Die Warnung kommt als Karte an |
| Discord | Kanaleinstellungen, Integrationen, Webhooks, Neuer Webhook § Fügen Sie seine Adresse ein |
| Gotify | Erstellen Sie auf Ihrem Gotify-Server eine Anwendung § Tragen Sie die Serveradresse und das Anwendungs-Token ein |
| Pushover | Tragen Sie Ihren Benutzerschlüssel und das Token einer Anwendung ein, die Sie auf pushover.net erstellt haben |
| PagerDuty | Fügen Sie einem Dienst eine Integration Events API v2 hinzu § Tragen Sie ihren Integrationsschlüssel ein § Ein Problem eröffnet einen Vorfall, und seine Entwarnung schliesst denselben Vorfall |
| Webhook | Alles, was einen JSON-POST annimmt, etwa n8n, Node-RED oder ein eigenes Skript § Die Nachricht enthält Titel, Text, Dringlichkeit, Art des Problems und Zeit § Ein Bearer-Token kann dazukommen |
| Home Assistant | Sendet jede Warnung zusätzlich über MQTT, siehe [Home Assistant und andere Systeme](#integrations) |

## Home Assistant und andere Systeme {#integrations}

Ein Admin richtet dies unter **Integrationen** ein und speichert es auf jedem Pi.

### Home Assistant über MQTT

Tragen Sie den Broker ein, meist das Mosquitto-Add-on von Home Assistant, mit Benutzer und Passwort, und drücken Sie **Broker testen**. Jeder Pi erscheint dann über MQTT Discovery von selbst als Gerät in Home Assistant, mit diesen Sensoren: DNS antwortet, hält die gemeinsame Adresse, Problem (mit den aktuellen Problemen als Attribute), Prozessortemperatur, DNS-Antwortzeit, Queries und Gesperrte heute, gesperrter Anteil, wartende Systemupdates, läuft seit, verdächtige Namen heute und die letzte Warnung. Jeder Pi meldet sich alle zwei Minuten, und seine Sensoren werden zehn Minuten nach der letzten Meldung unverfügbar, so zeigt sich dort ein ausgefallener Pi.

Haken Sie unter **Warnungen** die Option **Warnungen auch über MQTT senden** an, und jede Warnung kommt zusätzlich auf dem Topic `dnspairwatch/<Pi>/alert` als JSON an, bereit für eine Automation, etwa um eine Lampe blinken oder einen Lautsprecher sprechen zu lassen.

### Heartbeat

Ein Pi ohne Strom oder Leitung kann keine Warnung senden. Der **Heartbeat** deckt das ab: Alle zwei Minuten ruft jeder Pi, solange DNS antwortet, eine Adresse auf, die Sie ihm geben, zum Beispiel eine Prüfung bei healthchecks.io oder einen Push-Monitor in Uptime Kuma. Bleiben die Aufrufe aus, warnt Sie dieser Dienst. Geben Sie jedem Pi eine eigene Prüfung, damit Sie wissen, welcher ausgefallen ist.

### Verfügbarkeitsüberwachung, Prometheus und Grafana

`/api/health` antwortet auf jedem Pi mit 200, solange er DNS beantwortet und seine letzte Messung frisch ist, sonst mit 503, ohne Anmeldung. `/metrics` liefert die Messwerte im Prometheus-Format. Im Repository liegen ein fertiges Dashboard für Grafana, `contrib/grafana-dashboard.json`, und Warnregeln für Prometheus, `contrib/prometheus-rules.yml`. Syslog an ein SIEM steht unter [Der Audit-Trail](#audit).

### Warnungen und Befunde an ein SIEM

Syslog unter **Integrationen** sendet jeden Audit-Eintrag. Kreuzen Sie **Auch jede Warnung und jeden Befund senden** an, dann folgen Warnungen, Entwarnungen und Befunde, jeweils als ein JSON-Objekt mit der Art, einem Schweregrad von 0 bis 10, dem Text und seinen MITRE-ATT&CK-Techniken. Wählen Sie das Format JSON oder CEF, das ArcSight, QRadar und Microsoft Sentinel lesen. Splunk nimmt dieselben Ereignisse über seinen HTTP Event Collector (HEC) an: Geben Sie Adresse und Token an und drücken Sie **Testereignis senden**. Für einen Wazuh- oder Elastic-Agent auf den Pis kreuzen Sie die JSON-Lines-Datei an, die nach `/var/lib/dnspairwatch/events/events.jsonl` geht und bei 10 MB rotiert wird. Das Repository enthält einen Wazuh-Decoder, Regeln und die Schritte in `contrib/wazuh`.

### Domain-Reputation

Mit einem kostenlosen abuse.ch Auth-Key (von auth.abuse.ch) oder einem kostenlosen VirusTotal-API-Schlüssel fragt **Reputation prüfen** unter einem nachgeschlagenen Namen URLhaus, ThreatFox und VirusTotal, was sie darüber wissen. Gesendet wird nur der nachgeschlagene Name.

## Backups an mehreren Orten {#backups}

Jeder Pi bewahrt seine letzten 14 Konfigurations-Backups auf der eigenen Platte auf. Diese Kopie geht mit der Platte verloren, daher kann ein admin unter **Backups** bis zu sechs Ziele hinzufügen. Jedes Backup, das nächtliche und **Jetzt sichern**, wird an jedes eingeschaltete Ziel kopiert, und jede Kopie wird nach dem Eintreffen geprüft. **Test** sendet eine kleine Datei, prüft sie und entfernt sie. Jedes Ziel behält die neuesten Kopien jedes Pi, 30, wenn Sie nichts anderes wählen, so können alle Pis einen Ordner teilen.

| Ziel | So richten Sie es ein |
|---|---|
| NAS-Freigabe (SMB) | Legen Sie auf dem NAS einen freigegebenen Ordner und einen Benutzer mit Schreibrecht an § Geben Sie NAS-Adresse, Freigabe, Ordner, Benutzer und Passwort ein |
| Anderer Rechner (rsync über ssh) | Speichern Sie das Ziel einmal und öffnen Sie Backups erneut: Es zeigt den Schlüssel jedes Pi § Fügen Sie diese Zeile in `~/.ssh/authorized_keys` des Benutzers auf diesem Rechner ein und drücken Sie Test |
| Cloud (rclone) | Auf dem Pi: `sudo apt install rclone`, dann `sudo rclone config` und ein Remote anlegen § Für SharePoint oder OneDrive onedrive wählen, die automatische Konfiguration mit Nein beantworten, `rclone authorize "onedrive"` auf Ihrem Computer ausführen und das Ergebnis zurückkopieren § Google Drive, Dropbox, S3, Backblaze und viele mehr funktionieren genauso |
| Ein Ordner auf diesem Pi | Ein USB-Stick oder eine zweite Platte unter /mnt oder /media § Schützt vor einer beschädigten Datei, nicht vor dem Verlust des Pi |

Wählen Sie **Verschlüsseln, bevor es den Pi verlässt** für jedes Ziel, das Sie nicht ganz kontrollieren. Die Kopie wird dann mit AES 256 und Ihrer Passphrase verschlüsselt, und nur diese Passphrase öffnet sie:

```
openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -in backup.zip.enc -out backup.zip
```

Bewahren Sie die Passphrase nicht auf den Pis auf.

## Wartungsfenster {#maint}

Unter **Wartung** wählt ein admin einen Tag, eine Uhrzeit und welche Updates dann laufen: Systemupdates, Pi-hole, Docker-Container, Boot-Firmware und DNS Pair Watch selbst. Jeder Lauf beginnt mit einem Konfigurations-Backup und endet mit einem Neustart, wenn die Updates einen brauchen.

An jedem Standort sind die Pis nacheinander an der Reihe. Die Pis, die das Netzwerk nicht bedienen, kommen zuerst, der Pi mit der gemeinsamen Adresse zuletzt. Jeder nächste Pi beginnt nach der eingestellten Wartezeit, standardmässig 45 Minuten, und nur, wenn jeder Pi vor ihm gesund fertig ist und DNS beantwortet. Sonst überspringt er dieses Fenster, und eine Warnung sagt warum. Ein fehlgeschlagener Schritt beendet den Lauf dieses Pi. Standorte warten nicht aufeinander. Jede Karte zeigt, wie ihr letztes Fenster verlief, und jeder Schritt steht im Audit-Trail.

## Einstellungsverlauf {#history}

Jede gespeicherte Änderung in Einstellungen, Warnungen, Backups, Wartung und Integrationen behält eine Version, die letzten 60 auf jedem Pi. Unter **Einstellungsverlauf** sehen Sie, wer wann was geändert hat, vergleichen jede Version mit jetzt und stellen sie wieder her. Beim Wiederherstellen werden die aktuellen Einstellungen zuerst als Version behalten, Sie können also immer zurück. **Einstellungen exportieren** lädt sie als Datei herunter, und **Datei importieren** wendet eine solche Datei auf jeden Pi an, was auch der schnellste Weg ist, neue Pis gleich einzurichten. Passwörter, Tokens und Schlüssel verlassen die Pis nie: Eine exportierte Datei enthält stattdessen Sterne, und Wiederherstellen oder Importieren behält die aktuell gesetzten. Benutzer gehören nicht dazu.

## Zentralansicht {#central}

Die **Zentralansicht** zeigt mehrere Installationen nebeneinander, etwa die Wohnungen Ihrer Familie oder die Büros, die Sie betreuen, jede mit ihren Pis, ob sie DNS beantworten, ihren Problemen, den Queries pro Tag und der Version.

1. Melden Sie sich bei jeder Installation, die Sie beobachten wollen, als Admin an, öffnen Sie **Integrationen** und drücken Sie **Token für eine Zentralansicht erstellen**. Kopieren Sie Adresse und Token, die angezeigt werden. Das Token liest nur eine Zusammenfassung und kann sonst nichts.
2. Öffnen Sie auf Ihrer eigenen Installation die **Zentralansicht**, drücken Sie **Installation hinzufügen**, geben Sie einen Namen, die Adresse und das Token ein und drücken Sie **Auf diesem Pi speichern**.
3. Drücken Sie **Jetzt abfragen**, um sie sofort zu sehen. Ab dann fragt dieser Pi jede alle zwei Minuten ab.

Dieser Pi fragt ab, nicht Ihr Browser, die Seite funktioniert also überall, wo Sie Ihr eigenes Dashboard erreichen. Beim ersten Kontakt über HTTPS merkt er sich das Zertifikat der Installation und weigert sich, das Token einem Rechner zu senden, der später ein anderes zeigt. Nachdem Sie dort absichtlich Zertifikate gewechselt haben, drücken Sie **Sein Zertifikat vergessen**. Erreichen Sie Installationen anderswo über ein VPN wie WireGuard oder Tailscale, niemals über einen zum Internet geöffneten Port. Eine Warnung kann kommen, wenn eine Installation nicht erreichbar ist oder einer ihrer Pis kein DNS mehr beantwortet.

@ Ausfallsicherheit und Nachweise

## Failover mit keepalived {#failover}

Mit einer gemeinsamen Adresse verteilt Ihr Router eine einzige DNS-Adresse, und keepalived verschiebt sie zu einem anderen Pi, wenn der Pi, der sie hält, ausfällt. DNS Pair Watch kann das für Sie einrichten. Führen Sie das Installationsprogramm auf jedem Pi des Standorts mit `DPW_FAILOVER=1` aus:

```
sudo DPW_FAILOVER=1 DPW_PASSWORD='...' bash install.sh
```

Es installiert keepalived und schreibt `/etc/keepalived/keepalived.conf` aus den Einstellungen. Der erste Pi des Standorts in den Einstellungen ist der Haupt-Pi. Die anderen sind Backups in der Reihenfolge, in der sie aufgeführt sind. Die Pis sprechen direkt miteinander, ohne Multicast. Alle paar Sekunden führt keepalived eine Gesundheitsprüfung aus, die einen Pi nur als gesund zählt, solange `pihole-FTL` läuft und eine DNS-Frage beantwortet. So gibt ein Pi, dessen DNS gestoppt hat, die Adresse ab, auch wenn der Pi selbst noch läuft. Der Haupt-Pi übernimmt die Adresse 60 Sekunden nach seiner Genesung wieder, damit sie nicht hin und her springt.

> Sicherheit geht vor, denn ein Fehler legt DNS im ganzen Haus lahm. Die Einrichtung verweigert sich, wenn die gemeinsame Adresse bereits im Netzwerk antwortet und es keiner Ihrer Pis ist. Sie überschreibt nie eine keepalived-Konfiguration, die sie nicht geschrieben hat, ausser Sie setzen `DPW_FAILOVER_REPLACE=1`, und dann behält sie eine Kopie daneben. Testen Sie sie auf Ihren Pis und führen Sie dann eine Failover-Übung durch.

Die Zeile **keepalived** auf jeder Karte zeigt, ob der Pi die gemeinsame Adresse hält, in Bereitschaft ist oder einen Fehler hat, und ob keepalived von DNS Pair Watch oder von Ihnen eingerichtet wurde. `install.sh --uninstall` entfernt eine Konfiguration, die es geschrieben hat, stellt Ihre vorherige wieder her und lässt eine Einrichtung, die es nicht erstellt hat, unberührt. Um zu sehen, was die Einrichtung tun würde, ohne etwas zu ändern:

```
sudo python3 /usr/local/lib/dnspairwatch/dpw_failover.py check
```

DHCP-Failover gehört nicht dazu. nebula-sync kopiert die Pi-hole-Einstellungen zwischen den Pis.

## Ausfallsicherheit belegen {#proof}

### Failover-Übung

Auf dem Pi, der die gemeinsame Adresse hält, pausiert **Failover-Übung** keepalived dort und misst, wie lange ein anderer Pi braucht, um auf der gemeinsamen Adresse DNS zu beantworten. Sie wartet fünf Sekunden, um zu bestätigen, dass DNS läuft, setzt keepalived fort und misst den Rückweg. keepalived wird immer fortgesetzt, was auch geschieht. Die Karte zeigt die letzte Übung. Führen Sie sie einmal im Monat durch: Sie macht aus «es sollte umschalten» ein gemessenes Ergebnis.

### Verfügbarkeitsbericht

Unter **Bericht** wählt ein admin einen Monat und sieht oder lädt als PDF die DNS-Verfügbarkeit, jeden Ausfall mit seiner Dauer, die mittlere Wiederherstellungszeit, jeden Wechsel einer gemeinsamen Adresse, jede Failover-Übung und jede Wartungsaufgabe und Änderung aus allen Audit-Trails. Ein Standort gilt in einem 2-Minuten-Abschnitt als verfügbar, wenn mindestens einer seiner Pis seine DNS-Prüfung beantwortet hat. Bei mehreren Standorten gilt der Dienst nur als verfügbar, wenn jeder Standort, der gemeldet hat, verfügbar war, und der Bericht zeigt auch jeden Standort. Ein SHA-256-Fingerabdruck der Zahlen wird beim Erstellen des PDF in den Audit-Trail geschrieben, so lässt sich eine Kopie später prüfen. Für einen vollständigen Bericht muss jeder Pi erreichbar sein und Sie müssen auf jedem angemeldet sein.

### Überwachung und SIEM

Jeder Pi liefert Prometheus-Metriken unter `/metrics`: DNS verfügbar, Antwortzeit, Temperatur, die gemeinsame Adresse, Queries der letzten 24 Stunden, Backups, nebula-sync und ob der Audit-Trail intakt ist. Unter **Integrationen** erstellt ein admin ein Metrik-Token, das Prometheus als Bearer-Token sendet. Dort kann auch jeder Protokolleintrag per Syslog (RFC 5424, UDP oder TCP) an Wazuh, Splunk, Graylog oder ein anderes SIEM gehen, was zudem eine Kopie des Audit-Trails ausserhalb der Pis bewahrt.

Für eine Verfügbarkeitsüberwachung wie Uptime Kuma antwortet `/api/health` mit 200, solange der Pi DNS beantwortet und seine letzte Messung jünger als zehn Minuten ist, sonst mit 503. Dafür braucht es keine Anmeldung, und mehr verrät die Antwort nicht.

## Der Audit-Trail {#audit}

Jeder Pi zeichnet jede Anmeldung, jeden Fehlversuch und jede Sperre auf, jede Aufgabe mit wer sie angefordert hat und wie sie endete, jede Änderung an Einstellungen, Benutzern und Zertifikaten, jeden Download eines Backups und jedes Update. Jeder Eintrag trägt den Hash des vorherigen, so unterbricht ein geänderter, entfernter oder eingefügter Eintrag die Kette ab dieser Stelle. **Audit-Trail** zeigt die neuesten Einträge mit dem Ergebnis dieser Prüfung und exportiert den ganzen Bestand als CSV oder JSON-Zeilen. Bewahren Sie regelmässige Exporte anderswo auf: Wer volle Rechte auf einem Pi hat, könnte dessen Kette neu schreiben, aber nicht die Kopien, die Sie bereits haben.

Wird das Protokoll auf einem Pi grösser als 10 MB, wird es zu einem versiegelten Archiv daneben komprimiert, und die Kette läuft in einer neuen Datei weiter. Der Fingerabdruck jedes Archivs und das letzte Glied der Kette stehen in `anchor.json`, so bemerkt die Prüfung ein Archiv, das geändert oder entfernt wurde. Exporte und der PDF Bericht lesen die Archive weiterhin, und `sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py verify --full` prüft zusätzlich jedes Archiv Zeile für Zeile.

@ Sicherheit

## Sicherheit {#security}

Ein Admin öffnet **Sicherheit** in der Seitenleiste. Die Pis sehen jeden Namen, nach dem ein Gerät fragt, und was auf den Pis selbst geschieht. Das ist kein EDR und kein SIEM: Nichts hier kann in einen Laptop oder ein Telefon hineinsehen. Es erkennt, was DNS verrät, reagiert auf DNS-Ebene und gibt alles an Ihr SIEM weiter, falls Sie eines haben. Jeder Befund nennt seine MITRE-ATT&CK-Technik, damit ein SIEM ihn richtig einordnet.

### Pi-Überwachung

Alle zwei Minuten prüft sich jeder Pi als root selbst und bewahrt den letzten Stand dort auf, wo nur root ihn ändern kann. Eine Warnung kommt, wenn:

- sich jemand per SSH von einer Adresse anmeldet, die dieser Pi noch nie gesehen hat, oder es in zehn Minuten viele fehlgeschlagene SSH-Anmeldungen gibt (standardmässig zehn),
- ein Benutzer in die sudo-Gruppen kommt, sich die sudo-Regeln ändern oder einem Konto ein SSH-Schlüssel hinzugefügt wird,
- sich das Admin-Passwort, das App-Passwort oder das Zwei-Faktor-Geheimnis von Pi-hole ändert,
- sich die Adlists oder Upstream-DNS-Server von Pi-hole ändern, ohne dass das Dashboard darum gebeten hat. Eine Änderung aus dem Dashboard wird festgehalten, aber nicht gemeldet. Eine von nebula-sync kopierte Änderung erscheint auch auf dem Backup.

Der erste Lauf lernt nur, was da ist, die Installation löst also nie Warnungen aus.

### Netzwerk

Alle 30 Minuten fragt jeder Pi die DHCP-Server im Netzwerk, was sie verteilen würden, mit einer erfundenen Adresse, die nie eine Lease bekommt, und liest, welche DNS-Server der Router für IPv6 ankündigt. Eine Warnung kommt, wenn DHCP einen DNS-Server verteilt, der keiner der Pis ist, wenn ein zweiter DHCP-Server antwortet oder wenn IPv6-Router-Ankündigungen einen anderen DNS-Server nennen. Firmware-Updates von Routern setzen das bekanntlich ohne Hinweis zurück, und dann umgeht das ganze Haus Pi-hole. Adressen, die in Ordnung sind, etwa die IPv6-Adressen der Pis, gehören in die Einstellungen.

Dieselbe Tabelle zeigt die Schutzmechanismen von Pi-hole gegen Geräte, die still auf einen anderen Resolver wechseln: die Canary-Domain von Firefox, iCloud Private Relay und Designated Resolvers. **Einschalten** setzt einen, der aus ist, auf jedem Pi.

### Geräte

Jeder Pi sieht alle 30 Minuten über ARP nach, welche Geräte in seinen lokalen Netzwerken vorhanden sind, so erscheint auch ein Gerät, das die Pis nie nutzt. Drei Listen folgen:

- **Fragt die Pis nicht mehr**: ein seit Stunden anwesendes Gerät, das die Pis früher gefragt hat und seit 12 Stunden (Einstellung) keinen davon gefragt hat. Es nutzt sehr wahrscheinlich einen anderen DNS-Server oder DNS over HTTPS. Auch ein Fernseher im Standby kann hier erscheinen, also **Ignorieren** Sie ihn, sobald Sie es wissen.
- **Neue Geräte**: eine MAC-Adresse, die Pi-hole noch nie gesehen hat, beginnt Fragen zu stellen.
- **Anwesend, hat die Pis aber nie gefragt**: oft ein Switch, ein Access Point oder ein Drucker. Ein Telefon oder Laptop hier nutzt einen anderen DNS-Server.

Drücken Sie einmal **Die Pis verbinden**. Die Pis teilen dann einen Schlüssel, den nur sie kennen, und vergleichen die Geräte miteinander, so wirkt ein Gerät, das nur einen Pi fragt, auf dem anderen nicht still. Die Erkennung bleibt immer unvollständig, denn die Pis sehen nie Verkehr, der an ihnen vorbeigeht.

### Quarantine

**Quarantine**, neben einem Gerät in diesen Listen, neben einem verdächtigen Befund oder für jede eingegebene Adresse, setzt das Gerät auf jedem Pi in eine eigene Pi-hole-Gruppe. Jeder Name, nach dem es fragt, wird dann gesperrt, ausser einer kurzen Allowlist in den Einstellungen, etwa dem Update-Server Ihres Virenschutzes. **Herauslassen** bringt es genau in die Gruppen zurück, in denen es vorher war. Quarantine hindert ein Gerät daran, seine Server über Namen zu finden. Es hindert kein Gerät, das Adressen direkt oder einen anderen DNS-Server nutzt, also ziehen Sie den Stecker oder sperren Sie es auch im Router, wenn es darauf ankommt. Die Pis, die gemeinsame Adresse und der Router können nicht in Quarantine kommen, und die Deinstallation lässt zuerst jedes Gerät heraus.

Ein Eintrag der Allowlist, der mit `*.` beginnt, etwa `*.push.apple.com`, lässt den Namen und jeden Namen darunter durch. Ein Gerät in Quarantine wird an jeder Adresse erfasst, die die Pis für seine MAC-Adresse kennen, und bleibt erfasst, wenn es eine neue Adresse bekommt, denn jeder Pi prüft das alle zwei Minuten.

### Threat-Intelligence-Blocklists

Ein Druck fügt jedem Pi eine gepflegte Liste hinzu und aktualisiert Gravity. Die Threat Intelligence Feeds von HaGeZi bündeln Feeds von abuse.ch, zu Phishing, Betrug und Malware in einer Liste: mini passt zu einem Pi 3 oder Zero 2 W, medium ist die übliche Wahl, full braucht einen Pi 4 oder 5. Wählen Sie eine, sie schliessen einander ein. Die Liste der verschlüsselten DNS-Server (DoH, DoT, DoQ) hält Geräte davon ab, Pi-hole mit eigenem verschlüsseltem DNS zu umgehen. Pi-hole antwortet weiter, während Gravity neu aufgebaut wird.

### Canary-Namen

Erfinden Sie zwei oder drei Namen, die für einen Eindringling interessant klingen, etwa `backup-nas.home` oder `vpn-admin.home`, und tragen Sie sie in den Einstellungen ein. Nichts Legitimes fragt je danach, also löst jede Query nach einem davon oder einem Namen darunter sofort eine Warnung mit dem fragenden Gerät aus. Das kostet nichts und gibt fast nie Fehlalarm.

### Newly Registered Domains und regelmässige Meldungen

Unter **Verdächtiger Verkehr** erscheinen zwei weitere Muster. Ein Gerät, das eine in den letzten Wochen registrierte Domain nutzt (standardmässig 14 Tage), nach einer täglich erneuerten öffentlichen Liste, wird aufgeführt, denn Phishing und Malware leben meist auf frischen Domains. Diese Warnung ist standardmässig aus. Ein Gerät, das in sehr regelmässigen Abständen nach demselben ungewöhnlichen Namen fragt, erscheint als **Regelmässige Meldung**, so wie Malware sich bei ihrem Server meldet. Updater und Uhren tun dasselbe, deshalb wird das nur gezeigt, nie gemeldet.

### Beweisexport

Wählen Sie ein Gerät und bis zu 31 Tage und drücken Sie **Beweise herunterladen**. Das Zip enthält jede Query dieses Geräts von dem Pi, der die Seite bereitstellt, ein Manifest und ihren SHA-256-Fingerabdruck. Derselbe Fingerabdruck kommt in den Audit-Trail, dessen Hash-Kette später zeigt, dass der Export nicht verändert wurde. Weitere Adressen desselben Geräts (derselben MAC-Adresse) sind eingeschlossen.

### Vulnerability Scan

Nur für Ihre eigenen Netzwerke. Geben Sie die zu scannenden Netzwerke an oder lassen Sie das Feld leer für die Netzwerke, an denen der Pi hängt, wählen Sie die Anzahl der Ports und kreuzen Sie an, dass Ihnen diese Netzwerke und jedes Gerät darin gehören oder dass Sie die schriftliche Erlaubnis des Eigentümers haben. In einem Büro holen Sie diese Erlaubnis zuerst schriftlich ein. Netzwerke oder Geräte zu scannen, die Ihnen nicht gehören oder die Sie nicht verwalten, ist in vielen Ländern verboten. Der Scan nutzt nmap, installiert es beim ersten Mal und ist auf private Bereiche beschränkt, nichts breiter als ein /20 und 4096 Adressen auf einmal, in gemächlichem Tempo. Er listet offene Ports auf, die in einem Heim- oder Büronetz riskant sind, etwa Telnet, SMB, RDP, VNC, eine offene Docker-API oder ein Gerät, das selbst DNS beantwortet. Mit angekreuztem CVE-Feld sucht das vulners-Skript von nmap auch bekannte Schwachstellen der gefundenen Versionen, wobei Produktnamen und Versionen an vulners.com gehen.

## ResSec Control verbinden {#ressec}

ResSec Control, das Produkt von Resilience Guard für die Sicherheitslage, kann über die link API lesen, was die Pis sehen, und darauf reagieren. Es liest die Geräte und die Befunde, sendet Namen für die Geräte, lädt den Beweisexport eines Geräts herunter und setzt ein Gerät in Quarantine oder lässt es wieder heraus. Die link API antwortet nur über HTTPS, auf dem Port und mit dem Zertifikat des Dashboards, und nur auf einen Link-Token. Ein Link-Token öffnet sonst nichts auf dem Pi, und ein angemeldeter Benutzer kann die link API nicht nutzen.

1. Schalten Sie unter **Einstellungen** HTTPS ein, siehe [HTTPS](#https). Ohne HTTPS antwortet die link API gar nicht.
2. Geben Sie unter **Sicherheit**, **Verbundene Systeme** dem Token einen Namen wie `ResSec on NAS`, lassen Sie die vier Scopes angehakt und tragen Sie die Adresse des NAS ein, auf dem ResSec Control läuft, zum Beispiel `192.168.2.10`, damit der Token nur von dieser Adresse aus funktioniert. Ein Enddatum ist freiwillig.
3. Drücken Sie **Token erstellen** und kopieren Sie ihn. Er wird nur dieses eine Mal angezeigt, und der Pi behält nur seinen Fingerabdruck. Geht er verloren, ziehen Sie ihn zurück und erstellen einen neuen.
4. Geben Sie ResSec Control die Adresse des Pi, den Token und den Fingerabdruck des Zertifikats, der neben dem Namen des Pi steht. ResSec vergleicht diesen Fingerabdruck mit dem Zertifikat, das es liest, und sendet nichts, wenn sie sich unterscheiden.
5. Sind die Pis verbunden, drücken Sie neben dem Token **Nach … kopieren**, damit derselbe Token auch auf dem anderen Pi funktioniert.

Was jeder Scope erlaubt:

- `read`: die Geräte mit ihrem Zustand, die Befunde und Warnungen und die Geräte in Quarantine.
- `names`: die Namen, Besitzer und Schutzstufen senden, die ResSec für die Geräte führt. Die Pis zeigen den Namen neben der Adresse mit dem Zeichen **von ResSec verwaltet** und ändern deshalb nie etwas an Pi-hole.
- `evidence`: den Beweisexport eines Geräts für bis zu 31 Tage herunterladen, dasselbe Zip wie **Beweise herunterladen**. Der Audit-Trail nennt den Token.
- `quarantine`: ein Gerät in Quarantine setzen und wieder herauslassen. Die Allowlist von ResSec kommt zu der in den Einstellungen hinzu, und die Liste zeigt, wer es veranlasst hat und warum, zum Beispiel by john (ResSec).

**Zurückziehen** stoppt einen Token sofort. Jeder erstellte Token, jede Quarantine über einen Token, jede abgewiesene Anfrage und jedes Zurückziehen kommt mit dem Namen des Tokens in den Audit-Trail. Ein Token darf 60 Anfragen pro Minute stellen.

## HTTPS und die private Zertifizierungsstelle {#https}

Ohne HTTPS gehen das Dashboard und Ihr Passwort unverschlüsselt durch Ihr Netzwerk. Das ist in einem privaten Netzwerk, dem Sie vertrauen, vertretbar, und HTTPS ist besser, sobald andere Personen oder Gastgeräte es mitbenutzen.

Wählen Sie in den Einstellungen **HTTPS verwenden** und speichern Sie auf jedem Pi. Jeder Pi erstellt dann seine eigene kleine Zertifizierungsstelle und signiert ein Zertifikat für seine eigenen Adressen und die gemeinsame Adresse seines Standorts. Die Zertifizierungsstelle darf nur für Adressen in Ihren Heimnetzen und für die eigenen Namen dieses Pi bürgen, so könnte selbst jemand, der sie stiehlt, keine andere Website fälschen. Der Pi erneuert sein Zertifikat einen Monat vor Ablauf, und Geräte, die der Stelle vertrauen, akzeptieren das neue ohne Warnung.

### Jedem Pi einmal vertrauen

Öffnen Sie jeden Pi einmal über HTTPS und akzeptieren Sie die Warnung. Nutzen Sie dann in den Einstellungen für jeden Pi **Zertifizierungsstelle herunterladen** und vertrauen Sie dieser Datei auf jedem Gerät. Prüfen Sie, dass der angezeigte SHA-256-Fingerabdruck mit dem übereinstimmt, den Ihr Gerät zeigt.

| Gerät | Schritte |
|---|---|
| Mac | Doppelklicken Sie die Datei, die Schlüsselbundverwaltung fügt sie hinzu § Doppelklicken Sie DNS Pair Watch CA, öffnen Sie Vertrauen, setzen Sie Bei Verwendung dieses Zertifikats auf Immer vertrauen § Beenden Sie den Browser und öffnen Sie das Dashboard erneut |
| iPhone oder iPad | Öffnen Sie den Link in Safari und erlauben Sie den Download § Einstellungen, Allgemein, VPN und Geräteverwaltung, das Profil installieren § Einstellungen, Allgemein, Info, Zertifikatsvertrauenseinstellungen, volles Vertrauen einschalten |
| Windows | Doppelklicken Sie die Datei, Zertifikat installieren, Aktueller Benutzer § In Vertrauenswürdige Stammzertifizierungsstellen ablegen § Den Browser neu starten |

Nachdem Sie die Adresse eines Pi geändert haben, drücken Sie **Neue Zertifikate erstellen**. Eine Adresse im selben Heimnetz behält dieselbe Zertifizierungsstelle. Ein Zertifikat nennt nur Adressen, für die seine Stelle bürgen darf. Um IPv6-Adressen mit einer Stelle abzudecken, die vor Version 30 erstellt wurde, entfernen Sie auf diesem Pi `/var/lib/dnspairwatch/tls/ca.pem` und `ca.key`, drücken Sie **Neue Zertifikate erstellen** und vertrauen Sie der neuen Stelle noch einmal.

Ein eigenes Zertifikat installieren Sie mit `DPW_CERT` und `DPW_KEY`. Ein Pi, der sein Zertifikat nicht laden kann, fällt auf einfaches HTTP zurück, so erreichen Sie ihn immer.

### Let's Encrypt für einen eigenen Namen

Erreichen Sie das Dashboard unter einem eigenen Namen wie pihole.example.org, vertraut jeder Browser einem Zertifikat von Let's Encrypt, ohne dass Sie etwas installieren. DNS Pair Watch holt es über einen DNS-Eintrag, so muss kein Port zum Internet geöffnet werden. Die Zone des Namens muss bei Cloudflare liegen.

1. Erstellen Sie bei Cloudflare ein API-Token mit dem Recht, DNS dieser Zone zu bearbeiten.
2. Geben Sie in den **Einstellungen** jedem Pi seinen **DNS-Namen**, schalten Sie **HTTPS verwenden** ein und speichern Sie auf jedem Pi.
3. Tragen Sie unter **Let's Encrypt** das Token ein und, wenn Sie möchten, eine E-Mail-Adresse für Ablaufhinweise, haken Sie das Subscriber Agreement an, nachdem Sie es gelesen haben, und drücken Sie **Let's-Encrypt-Zertifikate holen**. Versuchen Sie zuerst den Testdienst, wenn Sie die Einrichtung prüfen wollen, ohne die Grenzen von Let's Encrypt zu verbrauchen.

Jeder Pi installiert bei Bedarf certbot, beweist seinen Namen und startet sein Dashboard neu. Öffnen Sie es von da an unter seinem Namen. certbot erneuert das Zertifikat selbst, und eine Warnung kommt, wenn eine Erneuerung fehlschlägt. Auch die Pis erreichen einander unter diesen Namen und prüfen die Zertifikate wie bei jeder Website.

## Signierte Versionen {#signed}

Jede Version trägt eine Signatur, `install.sh.sig`, erstellt mit dem Versionsschlüssel von DNS Pair Watch. Jeder Pi bewahrt den öffentlichen Teil dieses Schlüssels auf, und **Dashboard aktualisieren** sowie das Wartungsfenster installieren einen Download nur, wenn seine Signatur passt. Um ein heruntergeladenes Installationsprogramm von Hand zu prüfen:

```
echo 'dpw-release namespaces="dpw-release" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHd05FG0/NP9ELBqe5Dh+iasHjUNvSbMQCBj3oT2/SjN' > allowed_signers
ssh-keygen -Y verify -f allowed_signers -I dpw-release -n dpw-release -s install.sh.sig < install.sh
```

Die Antwort muss Good "dpw-release" signature lauten. Der Fingerabdruck des Schlüssels ist `SHA256:43mBndPgU/3X15CVIcLjbdW6zb6eeeQwJjqHNK3bWoI`.

## Von unterwegs zugreifen {#remote}

Öffnen Sie den Port des Dashboards nie auf Ihrem Router zum Internet. Nutzen Sie stattdessen eine private Netzwerkverbindung. Tailscale eignet sich gut: Installieren Sie es auf einem Pi, geben Sie Ihr Heimnetz als Subnetzroute frei, bestätigen Sie sie und installieren Sie Tailscale auf Ihrem Laptop oder Telefon. Ein WireGuard-VPN auf Ihrem Router leistet dasselbe. Pis an verschiedenen Standorten brauchen eine solche Verbindung ebenfalls untereinander, damit sie sich sehen und überwachen können.

Um das Dashboard als App zu öffnen: in Safari auf dem Mac **Ablage**, **Zum Dock hinzufügen**, in Chrome **Streamen, speichern und teilen**, **Verknüpfung erstellen**, **Als Fenster öffnen**, in Edge **Apps**, **Diese Website als App installieren**, und auf dem iPhone **Teilen**, **Zum Home-Bildschirm**.

## Ihre Daten {#data}

- Alles bleibt auf Ihren Pis, in `/var/lib/dnspairwatch`. Nichts wird an den Autor oder einen anderen Dienst gesendet, ausser was Sie selbst einschalten: Warnungen, Backup-Kopien anderswo, Syslog, MQTT, den Heartbeat und die Zentralansicht.
- Messwerte werden etwa 13 Monate aufbewahrt, unter 20 MB pro Pi.
- Query-Zahlen werden aus der eigenen Datenbank von Pi-hole gelesen, ohne sie zu ändern. Der Webdienst darf diese eine Datei lesen, die Blocklists von Pi-hole für das Nachschlagen, und sonst nichts von Pi-hole.
- Der einzige Verkehr, den die Pis ausserhalb Ihres Netzwerks erzeugen, ist eine Testabfrage alle 2 Minuten und die Tests von drei öffentlichen DNS-Diensten alle 5 Minuten. GitHub kontaktieren sie nur, wenn Sie das Dashboard aktualisieren.
- Ihr Browser fragt GitHub einmal pro Seitenaufruf, ob es eine neuere Version gibt, ohne Angaben über Sie oder Ihre Pis.
- Mit eingeschalteten Sicherheitsprüfungen lädt jeder Pi einmal am Tag die Liste der Newly Registered Domains von GitHub, etwa 60 MB für 14 Tage, und behält davon nur kurze Fingerabdrücke. Die DHCP-Prüfung und die Anwesenheitsprüfung bleiben in Ihrem eigenen Netzwerk. Domain-Reputation und die CVE-Suche des Scans senden einen Namen beziehungsweise Produktnamen und Versionen nur, wenn Sie sie nutzen.

@ Nachschlagen

## Die Selbstprüfung {#doctor}

Führen Sie auf jedem Pi aus:

```
sudo dnspairwatch-doctor
```

Sie geht alles durch, worauf DNS Pair Watch angewiesen ist, und sagt für jede Prüfung ok, WARN oder FAIL, mit dem, was zu tun ist. Sie prüft die Einstellungen und ob dieser Pi darin steht, Pi-hole und lokales DNS, die Dienste des Dashboards, dass das Dashboard über IPv4 und IPv6 antwortet, die Messwerte und Details, den Zugriff auf die Query-Datenbank, die Uhr, das Zertifikat, den Versionsschlüssel, die admins und den Audit-Trail, den freien Speicher, DNS und Version jedes anderen Pi, keepalived, nebula-sync und die Backup-Kopien. Sie ändert nichts. `--json` liefert dasselbe für ein Skript, und der Rückgabewert ist 1, wenn etwas defekt ist. Führen Sie sie nach der Installation, nach einem Update und immer dann aus, wenn etwas nicht stimmt.

## Fehlerbehebung {#trouble}

### Eine Karte meldet, dass ein Pi nicht erreichbar ist

Prüfen Sie, ob der Pi läuft und seine Adresse in den Einstellungen stimmt. Bei HTTPS öffnen Sie den Link auf der Karte und akzeptieren das Zertifikat. Auf dem Pi zeigt `sudo dnspairwatch-doctor`, was nicht stimmt.

### Eine Aufgabe meldet, dass kein anderer Pi an diesem Standort antwortet

Aufgaben, die DNS unterbrechen, brauchen einen anderen Pi desselben Standorts, der DNS beantwortet. Prüfen Sie, ob der andere Pi läuft und beide in den Einstellungen denselben Standort haben.

### Die Pis zeigen unterschiedliche Einstellungen oder Versionen

Führen Sie auf jedem Pi dasselbe Installationsprogramm aus und speichern Sie die Einstellungen dann von einer Seite aus auf jedem Pi.

### Messwerte sind alt oder fehlen

`sudo /usr/local/bin/dnspairwatch-collect` nimmt von Hand eine Messung und zeigt jeden Fehler.

### Zwei-Faktor-Codes werden abgelehnt

Die Uhr des Pi geht wahrscheinlich falsch. `timedatectl` zeigt sie, und `sudo timedatectl set-ntp true` schaltet die Zeitsynchronisierung ein.

### Chrome öffnet das Dashboard nicht

Geben Sie die Adresse vollständig mit `https://` ein. Mit HTTPS beantworten die Pis kein einfaches HTTP mehr.

### Eine IPv6-Adresse öffnet sich nicht

Schreiben Sie sie im Browser in eckige Klammern, zum Beispiel `http://[fd00::10]:8099`. Eine link-lokale Adresse, die mit fe80 beginnt, ist nicht nutzbar.

## Aktualisieren und entfernen {#update}

Zum Aktualisieren drücken Sie **Dashboard aktualisieren** auf jeder Karte, wenn eine neue Version erschienen ist, oder führen das neue `install.sh` auf jedem Pi nacheinander aus. Alles, was Sie eingestellt haben, bleibt. Zum Entfernen führen Sie `sudo bash install.sh --uninstall` aus. Es entfernt die Dienste und Programme und eine keepalived-Einrichtung, die es erstellt hat. Ihr Verlauf und Ihre Backups bleiben in `/var/lib/dnspairwatch`, bis Sie diesen Ordner löschen.

Kam DNS Pair Watch aus dem apt-Repository, aktualisiert **Dashboard aktualisieren** es über apt, ebenso wie Ihr gewohntes `sudo apt upgrade`.

## Einen Pi ersetzen {#replace}

Fällt ein Pi aus oder geht seine SD Karte oder SSD kaputt, beantworten die anderen Pis seines Standorts weiter DNS, und das Dashboard zeigt ihn als ausgefallen. So setzen Sie einen Ersatz an seine Stelle:

1. Installieren Sie Raspberry Pi OS auf der neuen Hardware und geben Sie ihr die Adresse des alten Pi, mit einer Reservierung im Router oder einer festen Adresse. Bekommt er eine neue Adresse, ändern Sie diese danach in den **Einstellungen** auf den anderen Pis.
2. Installieren Sie Pi-hole. Läuft nebula-sync auf dem Haupt Pi, bringt es Listen, Regeln und Einstellungen beim nächsten Lauf herüber. Sonst stellen Sie das neueste Teleporter-Backup wieder her. Sie liegt in `/var/lib/dnspairwatch/backups` auf den anderen Pis und an jedem Ort, der unter **Backups** steht.
3. Führen Sie das Installationsprogramm mit denselben Antworten und demselben Admin Passwort aus wie auf den anderen Pis. Melden Sie sich danach an, öffnen Sie **Benutzer** und drücken Sie **Die Benutzer von** einem anderen Pi **auf jeden anderen Pi kopieren**, damit der neue Pi die Benutzer, Passwörter und Zwei-Faktor-Anmeldung der anderen bekommt.
4. Ist HTTPS eingeschaltet, hat der neue Pi eine neue Zertifizierungsstelle erstellt. Vertrauen Sie ihr auf Ihren Geräten, siehe [HTTPS](#https), und führen Sie auf jedem anderen Pi `sudo rm /var/lib/dnspairwatch/conf/peer_ca*.pem` aus, damit sie die neue bei der nächsten Messung übernehmen.
5. Hat DNS Pair Watch keepalived eingerichtet, führen Sie das Installationsprogramm mit `DPW_FAILOVER=1` aus, damit der neue Pi seinen alten Platz in der Reihenfolge einnimmt.
6. Führen Sie `sudo dnspairwatch-doctor` auf jedem Pi des Standorts aus und danach die **Failover-Übung**.

Der Verlauf des alten Pi geht mit seiner Karte verloren, ausser Sie haben eine Kopie von `/var/lib/dnspairwatch`. Dasselbe gilt für seinen Audit-Trail, ausser es ging per syslog an ein SIEM. Das ist ein guter Grund, syslog einzuschalten.

## Barrierefreiheit {#a11y}

Das Dashboard und diese Hilfe zielen auf WCAG 2.1 und 2.2 Stufe AA, die Stufe, die von europäischen öffentlichen Stellen verlangt wird. Jede Änderung wird automatisch mit axe-core geprüft, hell und dunkel und in jeder Sprache, und die Prüfung schlägt bei jedem Fund fehl. Text hat in beiden Farbschemen genug Kontrast, jedes Feld hat eine Beschriftung, ein sichtbarer Ring zeigt, wo die Tastatur steht, ein Link ganz oben springt zum Dashboard, die einklappbaren Abschnitte auf dem Telefon funktionieren mit Tastatur und Bildschirmleser, die Sprache der Seite folgt Ihrer Wahl, und Bewegung hört auf, wenn Ihr System reduzierte Bewegung verlangt. Diagramme tragen eine kurze Beschreibung, und ihre Werte stehen ausgeschrieben in der Legende.

Eine automatische Prüfung findet nicht alles. Steht Ihnen etwas im Weg, eröffnen Sie bitte ein Issue auf GitHub und sagen Sie, womit Sie arbeiten, zum Beispiel VoiceOver auf einem iPhone.

## Befehlsübersicht {#commands}

| Befehl | Was er tut |
|---|---|
| `sudo dnspairwatch-doctor` | Die Selbstprüfung |
| `sudo bash install.sh` | Installiert oder aktualisiert |
| `sudo bash install.sh --uninstall` | Entfernt DNS Pair Watch |
| `sudo /usr/local/bin/dnspairwatch-collect` | Nimmt jetzt eine Messung |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_failover.py check` | Zeigt, was die Failover-Einrichtung tun würde |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py verify --full` | Prüft den ganzen Audit-Trail mit den Archiven |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_sec.py unlock` | Hebt jede Anmeldesperre auf |
| `systemctl status dnspairwatch-web` | Zeigt, ob das Dashboard läuft |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_guard.py tick` | Führt die Pi-Überwachung und die Netzwerkprüfungen jetzt aus |
| `sudo python3 /usr/local/lib/dnspairwatch/dpw_guard.py nrd force` | Lädt die Liste der Newly Registered Domains jetzt |

## Begriffe {#glossary}

| Begriff | Bedeutung |
|---|---|
| Standort | Ein Ort, dessen Pis dieselben Geräte bedienen und einander vertreten. |
| Gemeinsame Adresse | Die Adresse, die der Router als DNS-Server verteilt, jeweils von einem Pi des Standorts gehalten. |
| keepalived | Das Programm, das die gemeinsame Adresse zwischen den Pis verschiebt. |
| Failover | Der Wechsel der gemeinsamen Adresse zu einem anderen Pi, wenn der haltende ausfällt. |
| nebula-sync | Ein eigenständiges Werkzeug, das Pi-hole-Einstellungen von einem Pi auf die anderen kopiert. |
| Gravity | Die Datenbank der gesperrten Domains von Pi-hole, aus den Blocklists neu aufgebaut. |
| Teleporter | Das eigene Backup der Konfiguration von Pi-hole. |
| Audit-Trail | Die Aufzeichnung von allem, was auf einem Pi getan wurde, jeder Eintrag an den vorherigen gebunden. |
| Canary-Name | Ein Name, nach dem nichts Legitimes fragt, sodass jede Query danach zeigt, dass sich jemand umsieht. |
| Quarantine | Eine Pi-hole-Gruppe, in der einem Gerät jeder Name gesperrt wird ausser einer kurzen Allowlist. |
| Newly Registered Domains | In den letzten Wochen registrierte Domains, auf denen Phishing und Malware meist leben. |
| MITRE ATT&CK | Ein öffentlicher Katalog von Angriffstechniken, nach dem SIEMs Befunde ordnen. |
| SIEM | Ein System, das Sicherheitsereignisse aus vielen Quellen sammelt, etwa Wazuh, Splunk oder Sentinel. |

## Lizenz und Unterstützung {#licence}

DNS Pair Watch ist © 2026 John Zeppos und unter der MIT-Lizenz veröffentlicht. Sie dürfen es nutzen, kopieren, ändern und weitergeben, auch kommerziell, solange der Urheberrechtshinweis und die Lizenz dabei bleiben. Es kommt ohne jede Gewährleistung. Es wurde mit KI-Unterstützung nach dem Entwurf und unter der Leitung von John Zeppos geschrieben.

Pi-hole ist eine eingetragene Marke von Pi-hole LLC. Dieses Projekt ist nicht mit Pi-hole LLC verbunden und wird nicht von ihr unterstützt. Wenn DNS Pair Watch Ihnen nützt, unterstützen Sie bitte auch Pi-hole selbst.

Fragen, Ideen und Fehlermeldungen sind auf der [Projektseite auf GitHub](https://github.com/JZep2025/DNS-Pair-Watch) willkommen. Die weitere Arbeit unterstützen Sie unter [buymeacoffee.com/jzeppos](https://buymeacoffee.com/jzeppos).
