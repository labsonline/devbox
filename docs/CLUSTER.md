# Cluster

```shell
# Apply cluster configuration
k0sctl apply -c cluster/cluster.yaml

# Generate kubeconfig
k0sctl kubeconfig -c cluster/cluster.yaml >kubeconfig.yaml
export KUBECONFIG=$PWD/kubeconfig.yaml
```
