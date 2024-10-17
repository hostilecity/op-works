# OPS WORKS

## Running Terraform

- Authenticate with google cloud

```
gcloud auth login
```

- Initialize backend

```
terraform -chdir=tf-config init
```

- Apply config

```
terraform -chdir=tf-config apply
```