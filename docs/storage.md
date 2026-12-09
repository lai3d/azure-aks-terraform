# Storage

**English** | [简体中文](storage.zh-CN.md)

Persistent storage for pods, the CSI drivers behind it, and how it maps to AWS. (For where *Terraform state* is stored, see the README's "Remote state" section.)

## Built-in StorageClasses

| Use case | StorageClass | Backed by | Access mode |
|---|---|---|---|
| Databases, single-replica stateful apps | `managed-csi-premium` | Premium SSD managed disk | RWO |
| Dev / test, cheaper | `default` / `managed-csi` | Standard SSD | RWO |
| High IOPS, latency-sensitive | `managed-csi-premium-v2` | Premium SSD v2 | RWO |
| Files shared by many pods | `azurefile-csi` (`azurefile-csi-premium` for performance) | Azure Files (SMB) | RWX |

- Disk classes use `WaitForFirstConsumer`: the disk is created in the zone where the pod is scheduled.
- All built-in classes have `reclaimPolicy: Delete` — deleting the PVC deletes the disk. Create your own class with `reclaimPolicy: Retain` for data you must not lose.
- `Standard_D2s_v6` (the `s` = premium-storage capable) can use premium disks.
- Blob CSI (object storage as a filesystem) is off; enable with `storage_profile { blob_driver_enabled = true }` if needed. Usually it's better for apps to use the Blob SDK directly.

## csi-azuredisk-node — Azure Disk

| Part | Runs in | Does |
|---|---|---|
| Controller | AKS control plane (managed, not visible) | Calls Azure APIs: create/delete disk, attach/detach to VM, resize, snapshot |
| Node (`csi-azuredisk-node` DaemonSet) | Every node | Finds the attached device, formats it (first use), mounts it, bind-mounts into the pod |

PVC lifecycle:

1. PVC created (`storageClassName: managed-csi-premium`).
2. Pod is scheduled to a node.
3. Controller creates the disk in that node's zone and attaches it to the VM.
4. Node plugin formats (first time), mounts, and bind-mounts it into the pod.
5. If the pod moves to another node, the disk is detached and re-attached there — hence RWO only.

Containers (`3/3`): `azuredisk` (driver), `node-driver-registrar` (registers `disk.csi.azure.com` with kubelet), `liveness-probe`.

Each VM size has a maximum number of data disks (check the Azure docs for your size); pods with disk PVs beyond that limit on a node will fail to start there.

## csi-azurefile-node — Azure Files

Mounts Azure file shares (SMB or NFS) into pods. No VM attach is involved, so it doesn't count against the VM's disk limit, and many nodes can mount the same share (RWX).

| | Azure Disk | Azure Files |
|---|---|---|
| Type | Block device attached to a VM | Network file system (SMB/NFS) |
| Access | RWO | RWX |
| VM disk limit | Counts | Doesn't count |
| Zones | Disk pinned to a zone (unless ZRS) | ZRS shares are reachable from any zone |
| Performance | Low latency, high IOPS | Higher latency (network) |
| Typical use | Postgres, MySQL, Redis | Shared uploads, CMS assets, shared config |

- Dynamically provisioned shares live in Storage Accounts that AKS creates in the **node resource group** (`<prefix>-aks-nodes-rg`), not managed by Terraform.
- `azurefile-csi` = Standard_LRS (HDD, pay per use); `azurefile-csi-premium` = Premium_LRS (SSD, billed on provisioned size, min 100 GiB).
- Mount options: `mfsymlinks` (symlink support on SMB), `actimeo=30` (cache attributes 30s), `nosharesock` (separate connection per mount).
- For Linux permission semantics and better performance, use a custom NFS StorageClass (Premium only).

Containers (`4/4`): `azurefile` (driver), `node-driver-registrar`, `liveness-probe`, `azfilesrefresh` (refreshes auth tokens for identity-based mounts).

## Mapping to AWS

| Azure | AWS | Notes |
|---|---|---|
| **Azure Disk** (managed disks) | **EBS** | Block storage attached to one VM / EC2 instance |
| **Azure Files** (NFS) | **EFS** | Managed NFS, shared read/write |
| **Azure Files** (SMB) | **FSx for Windows File Server** | Managed SMB shares |
| Azure NetApp Files | FSx for NetApp ONTAP | High-performance enterprise NAS |
| Azure Blob Storage | S3 | Object storage |

CSI drivers map the same way: `disk.csi.azure.com` ↔ `ebs.csi.aws.com`, `file.csi.azure.com` ↔ `efs.csi.aws.com`.

### Disk tiers

| Azure Disk | Roughly EBS | Notes |
|---|---|---|
| Standard HDD | st1 / sc1 | Cheap, infrequent access |
| Standard SSD (`managed-csi`) | gp2 | General purpose, dev/test |
| Premium SSD (`managed-csi-premium`) | gp2 / io1 | Performance scales with size |
| **Premium SSD v2** (`managed-csi-premium-v2`) | **gp3** | Size, IOPS and throughput set independently |
| Ultra Disk | io2 Block Express | Highest IOPS, lowest latency |

Same: RWO, bounded by per-instance disk count/throughput limits, zonal by default.
Different: Azure has **ZRS disks** (synchronously replicated across 3 zones) so a pod can move zones with its disk; EBS has no equivalent — crossing AZs means restoring from a snapshot.

### File services

| | Azure Files | EFS | FSx for Windows |
|---|---|---|---|
| Protocol | **SMB and NFS** (NFS needs Premium) | NFS only | SMB only |
| Billing | Standard: usage; Premium: provisioned | Usage, elastic | Provisioned |
| Cross-zone | LRS / ZRS | Regional (multi-AZ) by default | Multi-AZ optional |

One Azure Files service covers what EFS + FSx for Windows cover on AWS.

### Picking one

| Need | AWS | Azure |
|---|---|---|
| Database volume | EBS gp3 | Premium SSD v2 or Premium SSD |
| Linux files shared by many pods | EFS | Azure Files NFS (Premium) |
| Windows / SMB shares | FSx for Windows | Azure Files SMB |
| Lots of files, images, backups | S3 | Blob Storage |
