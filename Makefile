KCONF=KUBECONFIG=~/.kube/k8spi
GITHUB_URL=https://github.com/kubernetes/dashboard/releases
# TODO: Upgrade to latest
VERSION_KUBE_DASHBOARD="v2.7.0"
ENVIRONMENT=yorgos

.PHONY: k3s-install
k3s-install:
	ansible-playbook --inventory k3s/ansible/inventory.yaml k3s/ansible/ha_cluster.yaml

cert-manager/helm/cert-manager.values.yaml:
	helm show values --version v1.19.1 jetstack/cert-manager > $@


.PHONY: cert-manager
cert-manager:
	helm upgrade --install cert-manager jetstack/cert-manager \
	  --namespace cert-manager \
	  --create-namespace \
	  --version v1.19.1 \
	  --values cert-manager/helm/cert-manager.values.yaml \
	  --set installCRDs=true \
      --set crds.enabled=true
	$(KCONF) kubectl apply --kustomize=cert-manager/overlays/$(ENVIRONMENT) --namespace cert-manager

crawl4ai/sealed_secret.yaml:
	kubeseal -f crawl4ai/secret/secret.yaml -w crawl4ai/sealed_secret.yaml --namespace crawl4ai

.PHONY: crawl4ai
crawl4ai: crawl4ai/sealed_secret.yaml
	$(KCONF) kubectl create namespace crawl4ai || true
	$(KCONF) kubectl apply --filename=crawl4ai/ --namespace crawl4ai


.PHONY: dashboard-install
dashboard-install:
	echo $(VERSION_KUBE_DASHBOARD)
	$(KCONF) kubectl apply --filename=https://raw.githubusercontent.com/kubernetes/dashboard/$(VERSION_KUBE_DASHBOARD)/aio/deploy/recommended.yaml --namespace kubernetes-dashboard

.PHONY: dashboard-user
dashboard-user:
	$(KCONF) kubectl apply --filename=dashboard/ --namespace kubernetes-dashboard

.PHONY: dashboard
dashboard: dashboard-install dashboard-user

.PHONY: home-assistant
home-assistant:
	helm upgrade --install homeassistant k8s-at-home/home-assistant \
		--namespace homeassistant \
		--create-namespace \
		--values home-assistant/hass.values.yaml \
		--atomic \
		--timeout 15m \
		--history-max 5

.PHONY: mosquitto
mosquitto:
	$(KCONF) kubectl create namespace mosquitto || true
	$(KCONF) kubectl apply --filename=mosquitto/ --namespace mosquitto

.PHONY: mariadb
mariadb:
	$(KCONF) kubectl create namespace databases || true
	$(KCONF) kubectl apply --filename=photoprism/mariadb/storage/ --namespace databases
	$(KCONF) kubectl apply --filename=photoprism/mariadb/ --namespace databases

.PHONY: mongodb
mongodb:
	$(KCONF) kubectl create namespace databases || true
	$(KCONF) kubectl apply --filename=unifi-controller/secret/secret.yaml --namespace databases
	$(KCONF) kubectl apply --filename=unifi-controller/mongodb/storage/ --namespace databases
	$(KCONF) kubectl apply --filename=unifi-controller/mongodb --namespace databases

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

open-webui/values.yaml:
	helm show values open-webui/open-webui > $@

.PHONY: open-webui
open-webui: open-webui/values.yaml
	helm upgrade --install open-webui open-webui/open-webui \
          --namespace open-webui \
          --create-namespace \
          --values open-webui/values.yaml

.PHONY: peergos-webdav
peergos-webdav:
	$(KCONF) kubectl create namespace peergos || true
	$(KCONF) kubectl apply --filename=peergos/ --namespace peergos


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

.PHONY: sealed-secrets
sealed-secrets:
	helm repo add sealed-secrets https://bitnami.github.io/sealed-secrets || true
	# helm repo update
	helm upgrade --install sealed-secrets sealed-secrets/sealed-secrets \
		--namespace kube-system \
		-f sealed-secrets/helm/values.yaml


.PHONY: shairport-sync
shairport-sync:
	$(KCONF) kubectl create namespace shairport-sync || true
	$(KCONF) kubectl apply --filename=shairport-sync/ --namespace shairport-sync

.PHONY: traefik
traefik:
	$(KCONF) kubectl apply --filename=traefik/ --namespace kube-system
#  kubectl apply --filename https://raw.githubusercontent.com/traefik/traefik/refs/tags/v3.3.6/docs/content/reference/dynamic-configuration/kubernetes-crd-definition-v1.yml
#  kubectl apply --filename https://raw.githubusercontent.com/traefik/traefik/v3.3.6/docs/content/reference/dynamic-configuration/kubernetes-crd-rbac.yml

.PHONY: unifi-controller
unifi-controller:
	$(KCONF) kubectl create namespace unifi || true
	$(KCONF) kubectl apply --filename=unifi-controller/secret/secret.yaml --namespace unifi
	$(KCONF) kubectl apply --filename=unifi-controller/ --namespace unifi

.PHONY: whisper-stt voice
voice:
	$(KCONF) kubectl create namespace voice || true
	$(KCONF) kubectl apply --filename=voice/pvc/ --namespace voice
	$(KCONF) kubectl apply --filename=voice/ --namespace voice

# Check http://marmelab.com/blog/2016/02/29/auto-documented-makefile.html
help: ## Print this help.
	@awk 'BEGIN {FS = ":.*?## "} /^[a-zA-Z_-]+:.*?## / {printf "\033[36m%-30s\033[0m %s\n", $$1, $$2}' $(MAKEFILE_LIST) | sort