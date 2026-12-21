# container

**Module:** `container/image`, `container/network`, `container/volume`, `container/run`
**Source:** `git::https://github.com/labsonline/devbox.git//container/<module>?ref=main`
**Requires:** Terraform >= 1.5; `docker` ~> 4.7; for the `apple` backend, Apple's `container` CLI 1.7 or later, `uv` and `yq` (mikefarah, v4)

## Description

Four small modules that wrap one container resource each: an image, a network, a volume and a running container. The service modules (Cosmian, BIND, NetBird, FRR, Traefik) compose them instead of declaring `docker_*` resources, so every service can run on either of two backends selected by `backend`: `docker` (the default, the Docker API) or `apple` (Apple's `container` CLI on macOS).

On the `docker` backend each module is a thin pass-through to the matching `docker_*` resource. On the `apple` backend each module creates a `terraform_data` resource that calls `scripts/container-driver.py` through `local-exec`. The driver reads its specification from the `SPEC` environment variable and passes a container's environment in a private (0600) `--env-file` that it deletes afterwards, so secrets never appear on a command line. It makes every action idempotent.

## Usage

```hcl
module "image" {
  source = "git::https://github.com/labsonline/devbox.git//container/image?ref=main"

  backend = var.container_backend
  name    = "traefik:v3.6"
}

module "network" {
  source = "git::https://github.com/labsonline/devbox.git//container/network?ref=main"

  backend = var.container_backend
  name    = "sandbox"
}

module "volume" {
  source = "git::https://github.com/labsonline/devbox.git//container/volume?ref=main"

  backend = var.container_backend
  name    = "sandbox-data"
}

module "run" {
  source = "git::https://github.com/labsonline/devbox.git//container/run?ref=main"

  backend  = var.container_backend
  name     = "sandbox"
  image    = module.image.image_id
  networks = [{ name = module.network.name }]
  volumes  = [{ volume_name = module.volume.name, container_path = "/data" }]
}
```

## Inputs

### container/image

| Name           | Type          | Default    | Required | Description                                                            |
| -------------- | ------------- | ---------- | -------- | ---------------------------------------------------------------------- |
| `backend`      | `string`      | `"docker"` | No       | Container backend: docker (Docker API) or apple (Apple container CLI). |
| `name`         | `string`      | -          | Yes      | Image reference (the tag, when built).                                 |
| `platform`     | `string`      | `null`     | No       | Target platform, such as `linux/amd64`.                                |
| `keep_locally` | `bool`        | `null`     | No       | Keep the image when the resource is destroyed.                         |
| `build`        | `object`      | `null`     | No       | Build from a local context instead of pulling.                         |
| `triggers`     | `map(string)` | `null`     | No       | Rebuild when any value changes.                                        |

### container/network

| Name          | Type           | Default    | Required | Description                                                            |
| ------------- | -------------- | ---------- | -------- | ---------------------------------------------------------------------- |
| `backend`     | `string`       | `"docker"` | No       | Container backend: docker (Docker API) or apple (Apple container CLI). |
| `name`        | `string`       | -          | Yes      | Name of the resource.                                                  |
| `labels`      | `map(string)`  | `{}`       | No       | Labels set on the resource.                                            |
| `ipam_config` | `list(object)` | `[]`       | No       | Address pools; apple only honours the first subnet.                    |

### container/volume

| Name          | Type     | Default                              | Required | Description                                                            |
| ------------- | -------- | ------------------------------------ | -------- | ---------------------------------------------------------------------- |
| `backend`     | `string` | `"docker"`                           | No       | Container backend: docker (Docker API) or apple (Apple container CLI). |
| `name`        | `string` | -                                    | Yes      | Name of the resource.                                                  |
| `owner`       | `string` | `null`                               | No       | uid:gid that owns the volume root.                                     |
| `chown_image` | `string` | `"docker.io/library/busybox:1.38.0"` | No       | Image used for the ownership change.                                   |

### container/run

| Name             | Type           | Default    | Required | Description                                                                                                                                                |
| ---------------- | -------------- | ---------- | -------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `backend`        | `string`       | `"docker"` | No       | Container backend: docker (Docker API) or apple (Apple container CLI).                                                                                     |
| `name`           | `string`       | -          | Yes      | Name of the resource.                                                                                                                                      |
| `image`          | `string`       | -          | Yes      | Image id (docker) or reference (apple): the image module's image_id output.                                                                                |
| `platform`       | `string`       | `null`     | No       | Target platform, such as `linux/amd64`.                                                                                                                    |
| `command`        | `list(string)` | `null`     | No       | Command to run, replacing the image's `CMD`.                                                                                                               |
| `entrypoint`     | `list(string)` | `null`     | No       | Entrypoint, replacing the image's `ENTRYPOINT`.                                                                                                            |
| `env`            | `list(string)` | `null`     | No       | KEY=value entries. Sensitive.                                                                                                                              |
| `user`           | `string`       | `null`     | No       | User to run as, as `uid:gid` or a name.                                                                                                                    |
| `capabilities`   | `object`       | `null`     | No       | Linux capabilities to `add` and `drop`.                                                                                                                    |
| `read_only`      | `bool`         | `null`     | No       | Mount the root filesystem read-only.                                                                                                                       |
| `tmpfs`          | `map(string)`  | `null`     | No       | Path to mount options.                                                                                                                                     |
| `volumes`        | `list(object)` | `[]`       | No       | Named volumes to mount: `volume_name` and `container_path`.                                                                                                |
| `ports`          | `list(object)` | `[]`       | No       | Ports to publish on the host.                                                                                                                              |
| `networks`       | `list(object)` | `[]`       | No       | Networks to attach, by name.                                                                                                                               |
| `network_mode`   | `string`       | `null`     | No       | Docker only.                                                                                                                                               |
| `labels`         | `map(string)`  | `{}`       | No       | Labels set on the resource.                                                                                                                                |
| `uploads`        | `list(object)` | `[]`       | No       | Files placed in the container before it starts. - executable: mode 0755 instead of 0644. - mode: an octal mode such as 0600 (keys), overriding executable. |
| `healthcheck`    | `object`       | `null`     | No       | Container health check.                                                                                                                                    |
| `must_run`       | `bool`         | `null`     | No       | False for one-shot containers that run to completion.                                                                                                      |
| `attach`         | `bool`         | `null`     | No       | Attach to the container's output.                                                                                                                          |
| `image_revision` | `string`       | `null`     | No       | The image module's image_revision output. On the apple backend a rebuilt image keeps its reference, so this is what makes the container run the new one.   |
| `wait`           | `bool`         | `null`     | No       | Wait for the container to be running and healthy before finishing. Defaults to true.                                                                       |
| `wait_timeout`   | `number`       | `null`     | No       | Seconds to wait for the healthcheck.                                                                                                                       |
| `restart`        | `string`       | `null`     | No       | Restart policy. Docker only.                                                                                                                               |
| `security_opts`  | `list(string)` | `null`     | No       | Docker security options, such as `no-new-privileges:true`. Docker only.                                                                                    |
| `sysctls`        | `map(string)`  | `null`     | No       | Kernel parameters set in the container. Docker only.                                                                                                       |
| `log_driver`     | `string`       | `null`     | No       | Logging driver. Docker only.                                                                                                                               |
| `log_opts`       | `map(string)`  | `null`     | No       | Logging driver options. Docker only.                                                                                                                       |
| `group_add`      | `list(string)` | `null`     | No       | Extra groups for the container user. Docker only.                                                                                                          |
| `hosts`          | `list(object)` | `[]`       | No       | Extra /etc/hosts entries.                                                                                                                                  |
| `privileged`     | `bool`         | `null`     | No       | Run privileged. Docker only.                                                                                                                               |

## Outputs

### container/image

| Name             | Description                                                                        |
| ---------------- | ---------------------------------------------------------------------------------- |
| `image_revision` | Changes whenever the image is rebuilt or pulled again.                             |
| `image_id`       | What a container should run: the Docker image id, or the image reference on apple. |

### container/network

| Name   | Description           |
| ------ | --------------------- |
| `name` | Name of the resource. |

### container/volume

| Name   | Description           |
| ------ | --------------------- |
| `name` | Name of the resource. |

### container/run

| Name          | Description                                                  |
| ------------- | ------------------------------------------------------------ |
| `name`        | Name of the resource.                                        |
| `id`          | Container ID.                                                |
| `exit_code`   | Exit code of a one-shot container.                           |
| `unsupported` | Settings the apple backend dropped (always empty on docker). |

## Resources Created

### container/image

- `docker_image.this`
- `terraform_data.apple`

### container/network

- `docker_network.this`
- `terraform_data.apple`

### container/volume

- `docker_volume.this`
- `terraform_data.docker_owner`
- `terraform_data.apple`

### container/run

- `terraform_data.checks`
- `docker_container.this`
- `terraform_data.apple`

## Notes

### Apple backend limits

Apple's `container` has no equivalent for some Docker settings. The `run` module drops these on the `apple` backend and lists them in its `unsupported` output: `restart`, `security_opts` (such as `no-new-privileges`), `sysctls`, `log_driver` and `log_opts`, `group_add`, `privileged`, `hosts` and fixed container IP addresses. It rejects `network_mode` (there is no host networking) and Docker socket mounts with an error. New volumes are root-owned; the `volume` module's `owner` input runs a `chown` through `chown_image`. On `apple` the driver does it when it creates the volume; on `docker` a `docker run` does it once per volume, so the Docker CLI must reach the same daemon as the provider. Changing `owner` or `chown_image` later does not replace the volume (it holds data) and is not applied to an existing one.

### Driver switches

Two environment variables control the driver. `CONTAINER_DRIVER_LOG` sets the log file (default `${TMPDIR}/container-driver.log`), and `CONTAINER_DRIVER_KEEP=1` keeps a container that failed its health wait, instead of removing it, so you can inspect it.

### Uploads

On the `docker` backend an upload is root-owned, mode 0644 (0755 with `executable`), because the provider's `upload` block takes neither a mode nor an owner. On the `apple` backend the driver builds a derived image `tf-<name>:<hash>` from the uploads, and there `mode` (such as `0600` for a key) and `owner` (`uid:gid`) are honoured. The hash covers the base image, the platform and the uploads, and older `tf-<name>:*` images are deleted after a rebuild and on destroy. Keep keys in a volume or an environment variable on Docker.

### Rebuilt images

On the `apple` backend an image keeps its reference when it is rebuilt, so pass the image module's `image_revision` output to the `run` module's `image_revision` input. It is part of the specification, so the container is replaced when the image is.

### Failures and waiting

The driver waits for the health check up to `wait_timeout`, gives up at once when the container has exited, and skips the wait when `wait` is false. A bad duration in a health check is reported as an error. `down` ignores an object that does not exist, but any other failure to delete (a network still in use, for example) fails the destroy.

### Development

The driver's unit tests use a fake `container` CLI and need no running container: `uv run python -m unittest discover -s scripts` from the repository root.

### Volumes survive destroy

Volumes hold keys, tokens and databases, so `prevent_destroy` is set on them. A `terraform destroy` stops at the first volume. Remove the volume from state and delete it yourself when you really want the data gone.
