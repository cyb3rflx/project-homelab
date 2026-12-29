#!/bin/bash

set -euo pipefail

while getopts c:w:n: flag; do
    case "${flag}" in
        c) CONTROL_PLANE_IP=${OPTARG};;
        w) WORKER_IP=${OPTARG};;
        n) CLUSTER_NAME=${OPTARG};;
	*) echo "Usage: $0 -c 192.168.178.20 -w 192.168.178.21 -n cluster-name"
	   exit 1;;

    esac
done


if [[ -z ${CONTROL_PLANE_IP:-} || -z ${WORKER_IP:-} || -z ${CLUSTER_NAME:-} ]]; then
	echo "Usage: $0 -c 192.168.178.20 -w 192.168.178.21 -n cluster-name"
	exit 1
fi


#Function to check if talos is ready, important cluster must have config to work.
talos_ready() {
	local max_wait_time_sec=180
	local wait_check_interval=5
	local wait_time=0
	echo "### Check if talos cluster is ready ###"
	while ! talosctl version --nodes "$CONTROL_PLANE_IP" --talosconfig=./talosconfig > /dev/null 2>&1
		do
			echo "### Waiting for talos cluster to get ready... ###"
			sleep "$wait_check_interval"
			((wait_time+=wait_check_interval))
			if [[ "$wait_time" -ge "$max_wait_time_sec" ]]; then
				echo "### Talos cluster is not ready ###" >&2
				talosctl version --nodes "$CONTROL_PLANE_IP" --talosconfig=./talosconfig >&2
				exit 1
			fi
		done
}

#Function to check if kubernetes api ready
kubernetes_ready() {
	local max_wait_time_sec=180
	local wait_check_interval=5
	local wait_time=0
	while [[ ! $(kubectl get nodes --no-headers 2>/dev/null | wc -l) -eq 2 ]]
		do
			echo "### Waiting for kubernetes api to get ready... ###"
			sleep "$wait_check_interval"
			((wait_time+=wait_check_interval))
			if [[ "$wait_time" -ge "$max_wait_time_sec" ]]; then
				echo "### Kubernetes api is not ready ###" >&2
				kubectl get nodes  >&2
				exit 1
			fi
		done

}



# 1.Check if talosctl is installed and instal it
echo "### Check if talosctl is installed ###"
if ! command -v talosctl > /dev/null; then
	echo "### Instaling talosctl ###"
      	curl -fsL https://talos.dev/install | sh
	echo "### Complete installing talosctl ###"
else
	echo "### talosctl is installed ###"
fi


# 2. Create secrets.yaml
if [[ ! -f secrets.yaml ]]; then
	echo "### Create secrets.yaml ###"
	talosctl gen secrets -o secrets.yaml
else
	echo "### Secrets exists ###"
fi


# 3. Create config
if [[ ! -f talosconfig && ! -f controlplane.yaml && ! -f worker.yaml ]]; then
	echo "### Create config ###"
	talosctl gen config "$CLUSTER_NAME" https://"$CONTROL_PLANE_IP":6443 --with-secrets secrets.yaml --config-patch-control-plane @patches/cilium-prep.yaml --config-patch-worker @patches/local-path-volume.yaml
elif [[ -f talosconfig && -f controlplane.yaml && -f worker.yaml ]]; then
	echo "### Config data exists ###"
else
	if [[ -t 0 ]]; then
		read -r -p "Config data are not complete - Would you like to recreate the complete config data? Press [y/N]:" recreate_config
       		recreate_config=${recreate_config:-n}
		if [[ "${recreate_config,,}" == y ]]; then
			echo "### Recreate config ###"
			talosctl gen config "$CLUSTER_NAME" https://"$CONTROL_PLANE_IP":6443 --with-secrets secrets.yaml --config-patch-control-plane @patches/cilium-prep.yaml --config-patch-worker @patches/local-path-volume.yaml --force
		else
			echo "Without complete config the program can't continue"
			exit 1
		fi
	else
		echo "Without complete config the program can't continue"
		exit 1
	fi
fi


# 4. Apply configuration
# Controlplane
if talosctl version --insecure --nodes "$CONTROL_PLANE_IP" >/dev/null 2>&1; then
	echo "### Apply configuration controlplane ###"
	if talosctl apply-config --insecure --nodes "$CONTROL_PLANE_IP" --file controlplane.yaml; then
		echo "### Controlplane configuration applied ###" 
	fi
elif talosctl version --talosconfig=./talosconfig --nodes "$CONTROL_PLANE_IP" >/dev/null 2>&1; then
	echo "### Controlplane configuration already applied ###"
else
	echo "### Controlplane is not reachable. Please check if the controlplane is running and the right IP was mentioned ###"
	exit 1
fi

#Worker
if talosctl version --insecure --nodes "$WORKER_IP" >/dev/null 2>&1; then
	echo "### Apply configuration worker"
	if talosctl apply-config --insecure --nodes "$WORKER_IP" --file worker.yaml; then
		echo "### Worker configuration applied ###"
	fi
elif talosctl version --talosconfig=./talosconfig --nodes "$WORKER_IP" >/dev/null 2>&1; then
	echo "### Worker configuration already applied ###"
else
	echo "### Worker is not reachable. Please check if the worker is running and the right IP was mentioned ###"
	exit 1
fi
	


# 5. Set Endpoints
if ! grep -w "$CONTROL_PLANE_IP" talosconfig >/dev/null; then
	echo "### Set endpoints ###"
	talosctl --talosconfig=./talosconfig config endpoints "$CONTROL_PLANE_IP"
	echo "### Endpoints set ###"
else
	echo "### Endpoints already set ###"
fi
	


# 6. Bootstrap cluster
# Wait if talos cluster is ready to communicate
talos_ready


# Check if cluster has has config and etcd don't run
if cluster_svc=$(talosctl get svc --talosconfig ./talosconfig --nodes "$CONTROL_PLANE_IP" -o json); then
	if ! jq -e 'select(.metadata.id == "etcd") | .' <<< "$cluster_svc" > /dev/null 2>&1; then
		echo "### Bootstrap cluster ###"
		talosctl bootstrap --nodes "$CONTROL_PLANE_IP" --talosconfig=./talosconfig
		echo "### Cluster is bootstrapped ###"
	elif jq -e 'select(.metadata.id == "etcd") | .spec.healthy' <<< "$cluster_svc" > /dev/null 2>&1; then
		echo "### Cluster already bootstrapped ###"
	else
		echo "### Cluster not ready for bootstrap - ###" >&2
		exit 1
	fi
else
	echo "### Node not ready for bootstrap ###" >&2
	exit 1
fi


# 7. Create kubeconfig
if [[ ! -f kubeconfig ]]; then
	echo "### Create kubeconfig ###"
	talosctl kubeconfig kubeconfig --nodes "$CONTROL_PLANE_IP" --talosconfig=./talosconfig
fi


# 8. Set kubeconfig
KUBECONFIG="$PWD"/kubeconfig
export KUBECONFIG


# 9. Install Cilium
# Wait if kubernetes api is ready to communicate
kubernetes_ready

#Check if talosconfig and etcd and cilium not installed
if talosctl version --talosconfig=./talosconfig --nodes "$CONTROL_PLANE_IP" >/dev/null && talosctl service etcd --talosconfig=./talosconfig --nodes "$CONTROL_PLANE_IP" | grep -w "STATE    Running" > /dev/null; then 
	echo "### Cilium ###"
	helm repo add cilium https://helm.cilium.io/ > /dev/null 2>&1 || true 
	helm repo update > /dev/null
	helm upgrade -i cilium cilium/cilium --version 1.20.6 --namespace kube-system --values cilium/values.yaml > /dev/null
	echo "### Cilium installed ###"
fi



# 10. Check if Kubernetes cluster is ready
echo "### Check if Kubernetes cluster is ready ###"
if kubectl wait --for=condition=Ready nodes --all --timeout=600s; then
	echo "### Kubernetes cluster is ready ###"
	kubectl get nodes
	echo "### Talos cluster was successfully created ###"
else
	echo "### Kubernetes cluster is not ready ###" >&2
	kubectl get nodes >&2
	exit 1
fi


# 11. Install local-path-provisioner
echo "### Install local-path-provisioner ###"
if kubectl kustomize local-path-provisioner | kubectl apply -f- > /dev/null; then
	echo "### local-path-provisioner is installed ###"
else
	echo "### Installation local-path-provisioner failed ###" >&2
	exit 1
fi



# 12. Install ArgoCD
if ! kubectl get namespace argocd > /dev/null 2>&1; then
	kubectl create namespace argocd > /dev/null
	echo "### Kubernetes namespace argocd created ###"
else
	echo "### Kubernetes namespace argocd was already created ###"
fi

echo "### Install/Update Argocd ###"
kubectl apply -n argocd --server-side --force-conflicts -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml > /dev/null

if kubectl wait --for=condition=Ready pods --all --namespace argocd --timeout=600s > /dev/null 2>&1; then
	echo "### ArgoCD is installed ###"
else
	echo "### ArgoCD installation failed ###" >&2
	exit 1
fi


# 13. ArgoCD deploy root app for app of apps
echo "### Deploy ArgoCD app of apps ###"
if kubectl apply -f bootstrap/root-app.yaml > /dev/null; then
	echo "### ArgoCD app of apps deployed ###"
else
	echo "### ArgoCD error deploying app of apps ###" >&2
	exit 1
fi


# 14. Init and unseal openbao
echo "### Openbao init phase ###"
OPENBAO_SECRET="$PWD/openbao.secret"

# Pod becomes Ready only after unseal, so wait for Running
wait_time=0
until [[ "$(kubectl get pod -n openbao openbao-0 -o jsonpath='{.status.phase}' 2>/dev/null)" == "Running" ]]; do
	echo "### Waiting for openbao-0 to be running... ###"
	sleep 5
	((wait_time+=5))
	if [[ "$wait_time" -ge 600 ]]; then
		echo "### openbao-0 is not running ###" >&2
		exit 1
	fi
done

# bao status returns exit code 2 when sealed -> || true because of set -e
bao_status() {
	kubectl exec -n openbao openbao-0 -- bao status -format=json 2>/dev/null || true
}

status=$(bao_status)
if [[ -z "$status" ]]; then
	echo "### Could not get openbao status ###" >&2
	exit 1
fi

if [[ "$(jq -r '.initialized' <<< "$status")" == "false" ]]; then
	if [[ -s "$OPENBAO_SECRET" ]]; then
		echo "### $OPENBAO_SECRET already exists but openbao is not initialized - aborting ###" >&2
		exit 1
	fi
	(
		umask 077
		kubectl exec -n openbao openbao-0 -- bao operator init -key-shares=3 -key-threshold=2 -format=json > "$OPENBAO_SECRET.tmp"
	)
	mv "$OPENBAO_SECRET.tmp" "$OPENBAO_SECRET"
	echo "### Openbao init successful ###"
else
	echo "### Openbao already initialized ###"
fi

# Unseal
if [[ "$(jq -r '.sealed' <<< "$(bao_status)")" == "true" ]]; then
	echo "### Unseal openbao ###"
	for i in 0 1; do
		key=$(jq -r ".unseal_keys_b64[$i]" "$OPENBAO_SECRET")
		kubectl exec -n openbao openbao-0 -- bao operator unseal "$key" > /dev/null
	done
	echo "### Openbao unsealed ###"
else
	echo "### Openbao already unsealed ###"
fi
