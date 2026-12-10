# KIDA durchsucht Mittelerde

Das KIDA-Labor zeigt zwei Dinge an einem kleinen, reproduzierbaren Aufbau. Erstens betreiben wir Elasticsearch und Kibana mit **Elastic Cloud on Kubernetes (ECK)** und prüfen, ob ein synthetischer Logeintrag einen Pod-Wechsel übersteht. Zweitens zeigen wir die Suchfunktionen von Elasticsearch an zehn Mittelerde-Figuren in einer Python-WebApp.

**Für KIDA ist OpenShift die Zielplattform.** Auf dem MacBook mit 18 GB RAM haben wir **Podman und kind** für den Versuch verwendet. Podman betreibt die Linux-VM und den kind-Node. kind stellt Kubernetes bereit. Der ECK-Operator erstellt daraus Elasticsearch und Kibana. Die App läuft als separater Pod und fragt Elasticsearch serverseitig ab.

![Architektur des KIDA Search Labs mit blau gruppiertem Elastic Stack und ECK](docs/architektur.png)

Der Anwendungsindex `mittelerde-figuren` enthält ausschließlich Beispieldaten. Der separate Index `kida-smoke-test` dient dem Logging- und Persistenztest. Ein Log-Collector gehört erst zum nächsten Ausbau des Labs.

| Komponente | Stand des Labs |
| --- | --- |
| Host und VM | macOS auf Apple Silicon, Podman-VM mit 2 vCPUs und rund 3,7 GiB RAM. Für eine neue VM sind 4 GiB ein brauchbarer Startwert. |
| Kubernetes | Ein kind-Node mit `kindest/node:v1.37.0` |
| ECK und Elastic Stack | ECK 3.6.0, Elasticsearch und Kibana 9.6.0, je ein Pod mit 1 GiB RAM |
| WebApp | Python 3.13, HTML und CSS, Image `localhost/kida-mittelerde:0.1.1` |

## Schnellstart

1. Das Repository klonen und ein Terminal im Projektordner öffnen. Alternativ über **Code → Download ZIP** herunterladen und entpacken.

   ```bash
   git clone https://github.com/LMey/KIDA-durchsucht-Mittelerde.git
   cd KIDA-durchsucht-Mittelerde
   ```
2. Auf dem Ziel-Mac bei Bedarf **Podman, kind, kubectl und jq** installieren. `curl` bringt macOS mit.

   ```bash
   brew install podman kind kubectl jq
   ```

3. Das Lab starten:

   ```bash
   bash start-lab.sh
   ```

Das Skript startet bei Bedarf die Podman-VM, richtet den lokalen kind-Cluster und den Elastic Stack ein, legt fehlende Demo-Dokumente an und erzeugt bei Bedarf einen auf den Demo-Index beschränkten API-Key im Zielcluster. Ein vorhandener Lab-Cluster und gültige Zugangsdaten werden wiederverwendet. Beim ersten Deployment baut Podman das App-Image für die CPU-Architektur des Zielrechners und lädt es in kind. Für die Ersteinrichtung braucht der Zielrechner Internetzugang, um Kubernetes- und Elastic-Images sowie die ECK-Manifeste zu laden.

Die Zeile `Suchtest erfolgreich: Gondor Schildkampf → Boromir.` bestätigt die Suche über die WebApp bis Elasticsearch. Danach hält das Skript den lokalen Port-Forward offen. Die WebApp ist unter [http://localhost:8080](http://localhost:8080) erreichbar. Falls Port 8080 belegt ist, z. B. `KIDA_WEB_PORT=8081 bash start-lab.sh` verwenden. Für einen reinen Setup- und Funktionstest eignet sich `bash start-lab.sh --no-forward`. Kibana lässt sich bei Bedarf mit dem Port-Forward aus Abschnitt 4 öffnen.

Der Schnellstart richtet den reproduzierbaren Demo-Stand ein. Eigene Indizes, PVC-Inhalte und Zugangsdaten verbleiben im jeweiligen Lab-Cluster. Nach einer Änderung am App-Code baut `KIDA_REBUILD=1 bash deploy-kind.sh` im bestehenden Lab ein neues Image und startet das WebApp-Deployment neu.

## 1. Podman und Kubernetes vorbereiten

Die Befehle in einem Mac-Terminal ausführen. Für die Beispiele ab Abschnitt 3 im Projektordner bleiben, in dem `Containerfile` und `deploy-kind.sh` liegen.

Wenn die Werkzeuge noch fehlen, können sie mit Homebrew installiert werden:

```bash
brew install podman kind kubectl
podman machine list
```

Wenn `podman-machine-default` bereits angezeigt wird, die vorhandene VM verwenden. Falls noch keine VM existiert, einmal initialisieren:

```bash
podman machine init --cpus 2 --memory 4096 --disk-size 50 podman-machine-default
```

Falls die VM gestoppt ist, starten. Anschließend die Verbindung prüfen:

```bash
podman machine start podman-machine-default
podman info
```

Erwartet wird eine Ausgabe über Host und Container-Storage. Läuft die VM bereits, reicht `podman info`.

Den Cluster einmalig erzeugen:

```bash
KIND_EXPERIMENTAL_PROVIDER=podman kind create cluster \
  --name kida-lab --image kindest/node:v1.37.0 --wait 5m

kubectl --context kind-kida-lab get nodes
kubectl --context kind-kida-lab get storageclass
```

Erwartet werden ein Node mit Status `Ready` und eine Standard-StorageClass:

```text
NAME                     STATUS   ROLES           VERSION
kida-lab-control-plane   Ready    control-plane   v1.37.0
```

## 2. ECK-Operator installieren

ECK 3.6 unterstützt die im Labor eingesetzte Kubernetes-Version 1.37. Der erste Befehl registriert die Ressourcentypen, der zweite startet den Operator.

```bash
kubectl --context kind-kida-lab apply -f \
  https://download.elastic.co/downloads/eck/3.6.0/crds.yaml

kubectl --context kind-kida-lab apply -f \
  https://download.elastic.co/downloads/eck/3.6.0/operator.yaml

kubectl --context kind-kida-lab -n elastic-system rollout status \
  statefulset/elastic-operator --timeout=5m
```

Bei der Erstinstallation erscheinen Meldungen wie `customresourcedefinition... created` und `statefulset.apps/elastic-operator created`. Der Rollout endet mit `partitioned roll out complete`. Eine erneute Anwendung der Manifeste kann `unchanged` melden.

## 3. Elasticsearch starten

```bash
kubectl --context kind-kida-lab create namespace kida-logging
kubectl --context kind-kida-lab apply -f lab/elasticsearch.yaml
kubectl --context kind-kida-lab -n kida-logging get pod kida-logs-es-default-0 -w
```

In einem vorhandenen Lab kann die Namespace-Erstellung übersprungen werden. Direkt nach `apply` kann der Pod noch fehlen. In dem Fall die Statusabfrage nach kurzer Zeit erneut starten. Sobald `kida-logs-es-default-0` **1/1 Running** ist, die Statusanzeige mit **Ctrl+C** verlassen und den Speicher prüfen:

```bash
kubectl --context kind-kida-lab -n kida-logging get elasticsearch,pod,pvc
```

Der PVC soll **Bound** sein.

Das Manifest verwendet einen Elasticsearch-Knoten, den von ECK standardmäßig angelegten 1-GiB-PVC und `node.store.allow_mmap: false`. Damit kann der Lab-Knoten mit dem vorhandenen Linux-Kernelparameter starten. Für den OpenShift-Betrieb wird diese Einstellung anhand der Node-Konfiguration neu bewertet.

### Logeintrag und Persistenz prüfen

Der Test nutzt den ECK-Service und prüft das TLS-Zertifikat mit der CA aus dem laufenden Pod. Das Passwort wird aus dem Secret gelesen und bleibt im Terminal unsichtbar.

```bash
es_password=$(kubectl --context kind-kida-lab -n kida-logging \
  get secret kida-logs-es-elastic-user \
  -o go-template='{{.data.elastic | base64decode}}')

es_api() {
  kubectl --context kind-kida-lab -n kida-logging exec kida-logs-es-default-0 \
    -c elasticsearch -- curl -fsS \
    --cacert /usr/share/elasticsearch/config/http-certs/ca.crt \
    -u "elastic:$es_password" "$@"
}

log_url="https://kida-logs-es-http.kida-logging.svc:9200/kida-smoke-test/_doc/1"
es_api -X PUT "$log_url" -H 'Content-Type: application/json' \
  -d "{\"@timestamp\":\"$(date -u +%FT%TZ)\",\"message\":\"KIDA ECK Testlog\",\"correlation\":{\"id\":\"kida-lab-001\"}}"
```

Erwartet wird `"result":"created"`, bei Wiederholung `"result":"updated"`. Jetzt **nur den Elasticsearch-Pod** neu erstellen lassen. Währenddessen ist der einzelne Elasticsearch-Knoten kurz unerreichbar.

```bash
kubectl --context kind-kida-lab -n kida-logging delete pod kida-logs-es-default-0
kubectl --context kind-kida-lab -n kida-logging wait \
  --for=create pod/kida-logs-es-default-0 --timeout=2m
kubectl --context kind-kida-lab -n kida-logging wait \
  --for=condition=Ready pod/kida-logs-es-default-0 --timeout=5m

es_api "$log_url"
unset es_password
```

Die beiden Wartebefehle melden `condition met`. Danach erwarten wir `"found":true` und die Correlation-ID `kida-lab-001`. Das StatefulSet nutzt beim Ersatz-Pod denselben PVC. Ein gelber Status für `kida-smoke-test` kann in diesem Aufbau vom nicht zugewiesenen Replikat kommen. Der separate Mittelerde-Index verwendet explizit null Replikate.

## 4. Kibana anbinden

```bash
kubectl --context kind-kida-lab apply -f lab/kibana.yaml
kubectl --context kind-kida-lab -n kida-logging get kibana,pod
```

Das Manifest verweist über `elasticsearchRef` auf `kida-logs`. ECK richtet die Verbindung ein. Sobald der Kibana-Pod **1/1 Running** ist, in einem eigenen Terminal-Tab starten:

```bash
kubectl --context kind-kida-lab -n kida-logging \
  port-forward svc/kida-logs-kb-http 5601:5601
```

```text
Forwarding from 127.0.0.1:5601 -> 5601
```

Den Tab offen lassen und [Kibana](https://localhost:5601) auf dem Mac öffnen. Das Zertifikat enthält `localhost` als Namen. Browser können dennoch vor der lokalen ECK-CA warnen, solange sie diese nicht als vertrauenswürdig kennen.

Die Anmeldung erfolgt als `elastic`. Der folgende macOS-Befehl kopiert das Passwort in die Zwischenablage. Im Browser einfügen, ohne es in Chat oder Repository zu übernehmen:

```bash
kubectl --context kind-kida-lab -n kida-logging \
  get secret kida-logs-es-elastic-user \
  -o go-template='{{.data.elastic | base64decode}}' | pbcopy
```

## 5. Mittelerde-Daten laden und Suche prüfen

1. In Kibana **Entwicklungstools → Console** öffnen.
2. [lab/mittelerde-console.txt](lab/mittelerde-console.txt) in den Editor kopieren. Pro Request den Cursor in den jeweiligen Block setzen und ihn mit **⌘+Enter** oder dem Ausführen-Button starten.
3. Zuerst Block 1 ausführen. `PUT /mittelerde-figuren` liefert `"acknowledged": true`. Bei einem vorhandenen Index diesen Schritt überspringen, sofern er bereits das Lab-Mapping verwendet.
4. Danach in Block 2 den Bulk-Import ausführen. Die Antwort muss `"errors": false` enthalten. Durch die stabilen Dokument-IDs lässt sich dieser Import wiederholen.
5. Die Blöcke 3 und 4 bestätigen den Datenstand und die kombinierte Suche. `_count` liefert **10**. Die Abfrage nach `Gandolph` liefert **Gandalf** mit Score **0,30** und der passenden Klausel `phonetisch`.

Die folgenden Beispiele funktionieren in Kibana und in der WebApp:

| Eingabe | Erwarteter Treffer | Warum? |
| --- | --- | --- |
| `Gandalf` | Gandalf vor Frodo | Der vollständige Name erhält einen Bonus von 25 Score-Punkten. Bei Frodo steht Gandalf in der Beschreibung. |
| `Poromir` | Boromir | `multi_match` mit `fuzziness: AUTO` gleicht den abweichenden Anfangsbuchstaben aus. |
| `Gandolph` | Gandalf | Die gespeicherte und die berechnete Soundex-Form lauten beide `G534`. |
| `Gondor Schildkampf` | Boromir | `combined_fields` findet die Begriffe gemeinsam über Herkunft und Fähigkeiten. |

Die Suche nach einem vollständigen Wert im Feld `rasse` ignoriert bei den vorhandenen Kategorien Groß- und Kleinschreibung. `Zauberer` findet Gandalf, `Hobbit` findet Frodo, Sam und Gollum. Entsprechende Treffer sind mit **Rasse** gekennzeichnet.

Der Name ist im Volltext stärker gewichtet als Herkunft und Fähigkeiten. Die Beschreibung hat das geringste Feldgewicht. Treffer können zu mehreren Klauseln passen, deren Beiträge im Gesamtscore zusammenlaufen. Die App nutzt `matched_queries`, um die passenden Klauseln anzuzeigen. Der Soundex-Code wird in Python berechnet und gegen ein Keyword-Feld abgeglichen. Der Elasticsearch-Stack kann dadurch für dieses Lab in der Standardkonfiguration bleiben.

![Kibana-Indexverwaltung mit dem Mittelerde-Index und zehn Dokumenten](docs/kibana-indexverwaltung.jpg)

## 6. Python-WebApp als Container starten

### Lesezugriff anlegen

In Kibana den fünften Block aus [lab/mittelerde-console.txt](lab/mittelerde-console.txt) ausführen. Die Antwort enthält `encoded`. Der API-Key hat Leserechte auf `mittelerde-figuren` und läuft nach 30 Tagen ab.

Im Projektordner ausführen und den kopierten Wert bei der Aufforderung einfügen. Beim Tippen oder Einfügen zeigt das Terminal keine Zeichen an:

```bash
bash set-api-key.sh
```

Erwartet wird eine Meldung wie `secret/kida-mittelerde-api serverside-applied`. Den Wert von `encoded` und die Console-Antwort mit dem Schlüssel lokal halten. Bei einer Schlüsselrotation den Request und das Skript erneut ausführen und anschließend das Deployment neu starten:

```bash
kubectl --context kind-kida-lab -n kida-logging rollout restart deployment/kida-mittelerde
```

### Bauen und deployen

```bash
bash deploy-kind.sh
```

Das Skript prüft die erforderlichen Secrets, verwendet ein passendes mitgeliefertes Image oder baut es aus dem `Containerfile` mit Podman. Dann lädt es das Image in den kind-Node und wendet [kubernetes.yaml](kubernetes.yaml) an. Das Ergebnis ist ein Deployment mit einem Pod und einem internen Service. Beim ersten Build lädt Podman gegebenenfalls das Python-Basisimage.

```text
deployment.apps/kida-mittelerde created
service/kida-mittelerde created
deployment "kida-mittelerde" successfully rolled out
```

Nach einer Änderung am Code erzwingt `KIDA_REBUILD=1 bash deploy-kind.sh` einen neuen Build und startet das Deployment neu. Der Container kann auch direkt in Podman laufen, wenn der Elasticsearch-Endpunkt aus der Podman-VM erreichbar ist und das TLS-Zertifikat zu dessen DNS-Namen passt. Die App erwartet `ELASTIC_URL`, `ELASTIC_CA_FILE` und `ELASTIC_API_KEY_FILE`. Für den vorhandenen Lab-Cluster setzt das Deployment diese Werte passend zum internen ECK-Service.

### Im Browser testen

In einem eigenen Terminal-Tab ausführen:

```bash
kubectl --context kind-kida-lab -n kida-logging \
  port-forward svc/kida-mittelerde 8080:8080
```

Erwartet wird `Forwarding from 127.0.0.1:8080 -> 8080`. Die WebApp unter [http://localhost:8080](http://localhost:8080) öffnen und auf **Gandolph** klicken. **Gandalf**, **Phonetisch**, **0,30** bestätigt den gesamten Weg vom Browser über Python bis zum ECK-Cluster. Der Browser spricht im Lab über den lokalen Port-Forward mit der WebApp. Die Verbindung von Python zu Elasticsearch verwendet HTTPS mit Zertifikatsprüfung.

![Suchergebnis für Gandolph mit Gandalf und dem Treffergrund Phonetisch](docs/webapp-gandolph.jpg)

## 7. Lab stoppen und wieder starten

**Die Port-Forwards sind lokale Terminalprozesse.** Nach dem Stoppen, Schließen der Tabs oder einem Neustart des Macs müssen sie neu gestartet werden. Ein Forward kann auch enden, wenn sein Ziel-Pod ausgetauscht wird.

### Stoppen

1. Beide Port-Forwards mit **Ctrl+C** beenden.
2. Den bestehenden kind-Node stoppen und danach die Podman-VM anhalten:

```bash
podman stop --time 60 kida-lab-control-plane
podman machine stop podman-machine-default
```

Erwartet werden der Name des gestoppten Containers und eine Meldung, dass die VM gestoppt wurde. Bei einer gemeinsam genutzten Podman-VM kann die VM für andere Container weiterlaufen.

### Wiederanlauf

```bash
# Wenn die VM gestoppt ist
podman machine start podman-machine-default

# Wenn der Node-Container gestoppt ist
podman ps -a --filter name=kida-lab-control-plane
podman start kida-lab-control-plane

kubectl --context kind-kida-lab wait \
  --for=condition=Ready node/kida-lab-control-plane --timeout=5m
kubectl --context kind-kida-lab -n elastic-system get pods
kubectl --context kind-kida-lab -n kida-logging get pods,pvc
```

Wenn der Node-Container in `podman ps -a` bereits **Up** anzeigt, den `podman start` überspringen. Erwartet werden **Ready** für den Node, **Running** für die Pods und **Bound** für den PVC. Auf demselben Node starten die Kubernetes-Workloads wieder mit der gespeicherten Konfiguration. App-Image, Testdaten und Secrets bleiben bei einem gewöhnlichen Stopp erhalten. Ein abgelaufener API-Key muss erneuert werden. Für den Wiederanlauf danach die beiden Port-Forwards aus den Abschnitten 4 und 6 in getrennten Tabs starten.

`kind delete cluster --name kida-lab` entfernt den Cluster samt seinem lokalen Speicher. `podman machine rm` entfernt die VM. Beide Befehle sind für einen normalen Stopp nicht erforderlich. Der Persistenztest aus Abschnitt 3 prüft einen Pod-Wechsel, ein kompletter VM-Neustart wurde für diese Anleitung nicht am laufenden Lab ausgelöst.

## 8. Fehler eingrenzen

| Symptom | Prüfung |
| --- | --- |
| Kubernetes-API nicht erreichbar | `podman machine list`, `podman ps -a --filter name=kida-lab-control-plane`, dann `kubectl --context kind-kida-lab get nodes` |
| Pod bleibt auf `Pending` | `kubectl --context kind-kida-lab -n kida-logging describe pod <pod-name>`. Die Events zeigen unter anderem fehlenden Speicher, einen nicht gebundenen PVC oder ein fehlendes Secret. |
| WebApp startet mit `ErrImageNeverPull` nicht | `bash deploy-kind.sh` prüfen. Der dort geladene Image-Tag muss mit `kubernetes.yaml` übereinstimmen. |
| Browser meldet »Verbindung abgelehnt« | Forward im Mac-Terminal starten und auf `Forwarding from 127.0.0.1` warten. Bei belegtem Port beispielsweise `8081:8080` verwenden. |
| WebApp öffnet sich, aber die Suche schlägt fehl | `kubectl --context kind-kida-lab -n kida-logging logs deployment/kida-mittelerde --tail=80`. HTTP 401 weist auf einen ungültigen oder abgelaufenen Key hin. HTTP 403 deutet auf fehlende Leserechte, HTTP 404 auf den fehlenden Index. |

## Übertragung nach OpenShift

Für das KIDA-Zielsystem mit dem Plattformteam die freigegebenen ECK- und Elastic-Versionen, Operator-Installation und Zuständigkeit für CRDs und RBAC abstimmen. Die Lab-Manifeste mit den Security Context Constraints, der StorageClass und der Node-Konfiguration für `vm.max_map_count` des Zielclusters abgleichen. Das App-Image über die vorgesehene Registry bereitstellen und die Zugriffspfade, TLS, Secrets, Ressourcen und Verfügbarkeit gemäß Zielbetrieb festlegen.

## Referenzen

- [Podman Machine](https://docs.podman.io/en/latest/markdown/podman-machine.1.html)
- [kind Quick Start](https://kind.sigs.k8s.io/docs/user/quick-start/)
- [Elastic Cloud on Kubernetes und Kompatibilität](https://www.elastic.co/docs/deploy-manage/deploy/cloud-on-k8s)
- [ECK auf OpenShift](https://www.elastic.co/docs/deploy-manage/deploy/cloud-on-k8s/deploy-eck-on-openshift)
- [ECK Volume Claim Templates](https://www.elastic.co/docs/deploy-manage/deploy/cloud-on-k8s/volume-claim-templates)
- [kubectl port-forward](https://kubernetes.io/docs/reference/kubectl/generated/kubectl_port-forward/)
