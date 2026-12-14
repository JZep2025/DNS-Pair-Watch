# DNS Pair Watch in Wazuh

DNS Pair Watch can hand its audit entries, alerts and findings to Wazuh in two ways. Each event is the same JSON
object either way, with `source` set to `dnspairwatch`, a `type` (audit, alert, resolved or test), a `kind` (canary,
threat, host, dhcp, bypass, device, nrd, scan and the others), a `severity` from 0 to 10, the `text`, and the MITRE
ATT&CK techniques in `mitre`.

## The JSON lines file, with a Wazuh agent on each Pi (recommended)

1. Under Integrations, tick "Write them to a JSON lines file on each Pi" and save.
2. Install the Wazuh agent on each Pi and add this to its `/var/ossec/etc/ossec.conf`:

```xml
<localfile>
  <log_format>json</log_format>
  <location>/var/lib/dnspairwatch/events/events.jsonl</location>
</localfile>
```

3. Copy `dnspairwatch_rules.xml` to `/var/ossec/etc/rules/` on the manager and restart the manager.

The file grows to 10 MB, then moves to `events.jsonl.1`, and two older files are kept.

## Syslog, without an agent

1. Under Integrations, switch on syslog to the manager's address, choose the format JSON and tick "Send every alert
   and finding too".
2. Let the manager listen for syslog from the Pis in `ossec.conf`:

```xml
<remote>
  <connection>syslog</connection>
  <port>514</port>
  <protocol>udp</protocol>
  <allowed-ips>192.168.2.0/24</allowed-ips>
</remote>
```

3. Copy `dnspairwatch_decoders.xml` to `/var/ossec/etc/decoders/` and `dnspairwatch_rules.xml` to
   `/var/ossec/etc/rules/`, then restart the manager.

Check a line with `/var/ossec/bin/wazuh-logtest` before you rely on it. The rules were written against Wazuh 4's rule
syntax and tested with sample events, not against every Wazuh version.

## Splunk, Elastic and others

Splunk takes the events straight from the HTTP Event Collector (HEC) under Integrations, with the source type
`dnspairwatch:json`. Elastic Agent collects the JSON lines file with a filestream input and the ndjson parser.
ArcSight, QRadar and Microsoft Sentinel read the CEF format over syslog.
