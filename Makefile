KCONF=KUBECONFIG=~/.kube/k8spi
GITHUB_URL=https://github.com/kubernetes/dashboard/releases
VERSION_KUBE_DASHBOARD=`curl -w '%{url_effective}' -I -L -s -S $(GITHUB_URL)/latest -o /dev/null | sed -e 's|.*/||'`

.PHONY: k3s-install
k3s-install:
	ansible-playbook --inventory k3s/ansible/inventory.yaml k3s/ansible/ha_cluster.yaml

.PHONY: cert-manager
cert-manager:
	helm install cert-manager jetstack/cert-manager \
		--namespace cert-manager \
	    --version v1.8.2 \
		--create-namespace \
		--values cert-manager/helm/cert-manager.values.yaml
	$(KCONF) kubectl apply --filename=cert-manager/ --namespace cert-manager

.PHONY: dashboard-install
dashboard-install:
	echo $(VERSION_KUBE_DASHBOARD)
	$(KCONF) kubectl create --filename=https://raw.githubusercontent.com/kubernetes/dashboard/$(VERSION_KUBE_DASHBOARD)/aio/deploy/recommended.yaml

.PHONY: dashboard-user
dashboard-user:
	$(KCONF) kubectl apply --filename=dashboard/ --namespace kubernetes-dashboard

.PHONY: dashboard
dashboard: dashboard-install dashboard-user

# Opens the dashboard from this computer only: prints a view-only login token that expires
# after an hour, then forwards https://localhost:8443 to the dashboard until Ctrl-C.
.PHONY: dashboard-open
dashboard-open:
	@$(KCONF) kubectl -n kubernetes-dashboard create token dashboard-viewer --duration=1h
	@echo
	@echo "Log in at https://localhost:8443 with the token above. The browser warns about the"
	@echo "dashboard's own certificate; that connection stays on this computer. Ctrl-C to close."
	$(KCONF) kubectl -n kubernetes-dashboard port-forward --address 127.0.0.1 svc/kubernetes-dashboard 8443:443

.PHONY: home-assistant
home-assistant:
	helm install homeassistant k8s-at-home/home-assistant \
		--namespace homeassistant \
		--create-namespace \
		--values home-assistant/hass.values.yaml

.PHONY: mosquitto
mosquitto:
	$(KCONF) kubectl create namespace mosquitto || true
	@$(KCONF) kubectl -n mosquitto get secret mosquitto-passwd >/dev/null || { echo "Run 'make mosquitto-passwd' first: Mosquitto cannot start without its passwords."; exit 1; }
	$(KCONF) kubectl apply --filename=mosquitto/ --namespace mosquitto

# Creates or replaces the Secret holding the passwords of Mosquitto's users. It asks for each
# password twice, in a short-lived pod; only the password hashes are stored.
.PHONY: mosquitto-passwd
mosquitto-passwd:
	$(KCONF) kubectl create namespace mosquitto || true
	$(KCONF) kubectl -n mosquitto delete pod mosquitto-passwd --ignore-not-found --now
	$(KCONF) kubectl -n mosquitto run mosquitto-passwd --image=eclipse-mosquitto:2.0.23 --restart=Never --command -- sleep 600
	$(KCONF) kubectl -n mosquitto wait --for=condition=Ready --timeout=2m pod/mosquitto-passwd
	$(KCONF) kubectl -n mosquitto exec -it mosquitto-passwd -- sh -c 'for u in homeassistant tasmota; do echo "Password for MQTT user $$u"; mosquitto_passwd $$([ -f /tmp/passwd ] || echo -c) /tmp/passwd $$u || exit 1; done'
	tmp=$$(mktemp) && trap 'rm -f "$$tmp"' EXIT && \
	$(KCONF) kubectl -n mosquitto exec mosquitto-passwd -- cat /tmp/passwd > "$$tmp" && test -s "$$tmp" && \
	$(KCONF) kubectl -n mosquitto create secret generic mosquitto-passwd --from-file=passwd="$$tmp" --dry-run=client -o yaml | $(KCONF) kubectl apply -f -
	$(KCONF) kubectl -n mosquitto delete pod mosquitto-passwd --now

# Tests the Mosquitto manifests in Docker: logins, what each user may read and write, the
# init container, and the upgrade from 2.0.11. Changes nothing on the cluster.
.PHONY: mosquitto-test
mosquitto-test:
	bash mosquitto/test/e2e.sh

.PHONY: mariadb
mariadb:
	$(KCONF) kubectl create namespace databases || true
	$(KCONF) kubectl apply --filename=photoprism/mariadb/storage/ --namespace databases
	$(KCONF) kubectl apply --filename=photoprism/mariadb/ --namespace databases

.PHONY: mimic3
mimic3:
	$(KCONF) kubectl create namespace mycroft || true
	$(KCONF) kubectl apply --filename=mimic3-tts/pvc/ --namespace mycroft
	$(KCONF) kubectl apply --filename=mimic3-tts/ --namespace mycroft

nas-shutdown:
	$(KCONF) kubectl scale --replicas=0 --timeout=1m statefulset/unifi-controller --namespace unifi
	$(KCONF) kubectl scale --replicas=0 --timeout=1m statefulset/photoprism --namespace photoprism
	$(KCONF) kubectl scale --replicas=0 --timeout=1m deployment/photoprism-mariadb --namespace databases
	$(KCONF) kubectl scale --replicas=0 --timeout=1m deployment/nextcloud --namespace nextcloud
	$(KCONF) kubectl scale --replicas=0 --timeout=1m deployment/nextcloud-postgres --namespace nextcloud
	$(KCONF) kubectl scale --replicas=0 --timeout=1m deployment/mimic3-tts --namespace mycroft

nas-restart:
	$(KCONF) kubectl scale --replicas=1 --timeout=5m statefulset/unifi-controller --namespace unifi
	$(KCONF) kubectl scale --replicas=1 --timeout=5m statefulset/photoprism --namespace photoprism
	$(KCONF) kubectl scale --replicas=1 --timeout=5m deployment/photoprism-mariadb --namespace databases
	$(KCONF) kubectl scale --replicas=1 --timeout=5m deployment/nextcloud --namespace nextcloud
	$(KCONF) kubectl scale --replicas=1 --timeout=5m deployment/nextcloud-postgres --namespace nextcloud
	$(KCONF) kubectl scale --replicas=1 --timeout=5m deployment/mimic3-tts --namespace mycroft

.PHONY: nextcloud
nextcloud:
	$(KCONF) kubectl create namespace nextcloud || true
	$(KCONF) kubectl apply --filename=nextcloud/postgres/ --namespace nextcloud
	$(KCONF) kubectl apply --filename=nextcloud/secret.yaml --namespace nextcloud
	helm install nextcloud nextcloud/nextcloud \
   		--namespace nextcloud \
    	--values nextcloud/nextcloud.values.yml

nextcloud-clean:
	helm uninstall nextcloud --namespace nextcloud

.PHONY: nfs-install
nfs-install:
	$(KCONF) kubectl apply --filename=nfs-subdir/rbac.yaml
	$(KCONF) kubectl apply --filename=nfs-subdir/standard/
  # enable if you have 2 types of SSD on your Network-Attached Storage (NAS) and you want to have
  # 2 storage classes: one for SSD, one for HDD.
	#$(KCONF) kubectl apply --filename=nfs-subdir/fast/


.PHONY: photoprism
photoprism:
	$(KCONF) kubectl create namespace photoprism || true
	$(KCONF) kubectl apply --filename=photoprism/storage/ --namespace photoprism
	$(KCONF) kubectl apply --filename=photoprism/ --namespace photoprism

.PHONY: pihole
pihole:
	helm install pihole mojo2600/pihole \
    	--namespace pihole \
    	--create-namespace \
    	--values pi-hole/pihole.values.yml


.PHONY: shairport-sync
shairport-sync:
	$(KCONF) kubectl create namespace shairport-sync || true
	$(KCONF) kubectl apply --filename=shairport-sync/ --namespace shairport-sync

.PHONY: traefik
traefik:
	$(KCONF) kubectl apply --filename=traefik/ --namespace kube-system

.PHONY: unifi-controller
unifi-controller:
	$(KCONF) kubectl create namespace unifi || true
	$(KCONF) kubectl apply --filename=unifi-controller/ --namespace unifi
