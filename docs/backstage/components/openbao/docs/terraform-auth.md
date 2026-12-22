# Terraform auth backends

## Kubernetes auth backend

The Kubernetes auth backend in Terraform requires the following information.

Get `HOST`:

```shell
kubectl config view --minify -o jsonpath="{.clusters[0].cluster.server}"
```

Get `CA_CERT`:

```shell
kubectl get secret openbao-auth -n secops -o jsonpath="{.data['ca\.crt']}"
```

Get `SA_TOKEN`:

```shell
kubectl get secret openbao-auth -n secops -o jsonpath="{.data.token}"
```

**Important**: update the service account tokens when Terraform recreates the
service account.
