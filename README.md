# project-homelab

Sets up a Kubernetes cluster on [Talos Linux](https://www.talos.dev/) with one control plane and one worker node. Cilium is installed as the CNI (replacing kube-proxy), followed by ArgoCD with an app-of-apps (work in progress).

## Requirements

- Two nodes booted from the Talos ISO and running in maintenance mode
- A second disk `/dev/sdb` (15-20 GB) in the worker for the local path provisioner
- `kubectl`, `helm`, `jq` and `curl` on your local machine (`talosctl` is installed by the script if missing)

## Usage

```bash
./setup.sh -c <control-plane-ip> -w <worker-ip> -n <cluster-name>
```

The script creates `secrets.yaml`, `talosconfig`, `controlplane.yaml`, `worker.yaml` and `kubeconfig` in the project folder. These files contain the cluster credentials and are excluded from the repo by `.gitignore`.

To access the cluster afterwards:

```bash
export KUBECONFIG=$PWD/kubeconfig
kubectl get nodes
```
