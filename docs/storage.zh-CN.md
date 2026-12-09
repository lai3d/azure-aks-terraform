# 存储

[English](storage.md) | **简体中文**

Pod 的持久存储、背后的 CSI 驱动，以及和 AWS 的对应关系。（Terraform state 存在哪里，见 README 的「远程状态」一节。）

## 集群自带的 StorageClass

| 场景 | StorageClass | 底层 | 访问模式 |
|---|---|---|---|
| 数据库、单副本有状态服务 | `managed-csi-premium` | Premium SSD 托管磁盘 | RWO |
| 开发测试，省钱 | `default` / `managed-csi` | Standard SSD | RWO |
| 高 IOPS、对延迟敏感 | `managed-csi-premium-v2` | Premium SSD v2 | RWO |
| 多个 Pod 共享文件 | `azurefile-csi`（要性能用 `azurefile-csi-premium`） | Azure Files（SMB） | RWX |

- 磁盘类 StorageClass 是 `WaitForFirstConsumer`：Pod 调度到哪个可用区，磁盘就建在哪个区。
- 自带的 StorageClass 回收策略都是 `Delete`，删除 PVC 磁盘也跟着删。重要数据请自建 `reclaimPolicy: Retain` 的 StorageClass。
- `Standard_D2s_v6`（`s` 表示支持 Premium 存储）可以使用 Premium 磁盘。
- Blob CSI（把对象存储挂成文件系统）默认关闭，需要时在 Terraform 里加 `storage_profile { blob_driver_enabled = true }`。一般更推荐应用直接用 Blob SDK。

## csi-azuredisk-node：Azure Disk

| 部分 | 运行位置 | 职责 |
|---|---|---|
| Controller | AKS 控制面（托管，看不到） | 调用 Azure API：创建/删除磁盘、attach/detach 到 VM、扩容、快照 |
| Node（`csi-azuredisk-node` DaemonSet） | 每个节点 | 找到已 attach 的磁盘设备，首次使用时格式化，mount 后再 bind-mount 进 Pod |

PVC 的生命周期：

1. 创建 PVC（`storageClassName: managed-csi-premium`）。
2. Pod 被调度到某个节点。
3. Controller 在该节点所在可用区创建磁盘，并 attach 到 VM。
4. Node 插件格式化（首次）、mount，再挂进 Pod。
5. Pod 迁移到别的节点时，磁盘先 detach 再 attach 到新节点，所以只支持 RWO。

容器（`3/3`）：`azuredisk`（驱动本身）、`node-driver-registrar`（向 kubelet 注册 `disk.csi.azure.com`）、`liveness-probe`。

每种 VM 规格能挂的数据盘数量有上限（具体以 Azure 文档为准），超出后，这个节点上使用磁盘 PV 的 Pod 会启动失败。

## csi-azurefile-node：Azure Files

把 Azure 文件共享（SMB 或 NFS）挂载进 Pod。不需要 attach 到 VM，所以不占 VM 的磁盘配额，多个节点可以同时挂载同一个共享（RWX）。

| | Azure Disk | Azure Files |
|---|---|---|
| 本质 | 挂到 VM 上的块设备 | 网络文件系统（SMB/NFS） |
| 访问模式 | RWO | RWX |
| VM 磁盘配额 | 占用 | 不占用 |
| 可用区 | 磁盘固定在某个区（ZRS 除外） | ZRS 共享可跨区访问 |
| 性能 | 延迟低、IOPS 高 | 网络延迟较高 |
| 典型用途 | Postgres、MySQL、Redis | 共享上传目录、CMS 素材、共享配置 |

- 动态创建的文件共享位于 AKS 在**节点资源组**（`<prefix>-aks-nodes-rg`）里创建的 Storage Account 中，不由 Terraform 管理。
- `azurefile-csi` 是 Standard_LRS（HDD，按用量计费）；`azurefile-csi-premium` 是 Premium_LRS（SSD，按预配容量计费，最小 100 GiB）。
- 挂载参数：`mfsymlinks`（SMB 支持符号链接）、`actimeo=30`（文件属性缓存 30 秒）、`nosharesock`（每个挂载独立连接）。
- 需要 Linux 文件权限语义和更好的性能时，可以自定义 NFS 协议的 StorageClass（仅 Premium）。

容器（`4/4`）：`azurefile`（驱动本身）、`node-driver-registrar`、`liveness-probe`、`azfilesrefresh`（基于身份认证挂载时刷新认证令牌）。

## 和 AWS 的对应关系

| Azure | AWS | 说明 |
|---|---|---|
| **Azure Disk**（托管磁盘） | **EBS** | 块存储，挂到单台 VM / EC2 |
| **Azure Files**（NFS） | **EFS** | 托管 NFS，共享读写 |
| **Azure Files**（SMB） | **FSx for Windows File Server** | 托管 SMB 共享 |
| Azure NetApp Files | FSx for NetApp ONTAP | 高性能企业级 NAS |
| Azure Blob Storage | S3 | 对象存储 |

CSI 驱动也一一对应：`disk.csi.azure.com` ↔ `ebs.csi.aws.com`，`file.csi.azure.com` ↔ `efs.csi.aws.com`。

### 磁盘性能层级

| Azure Disk | 大致对应 EBS | 特点 |
|---|---|---|
| Standard HDD | st1 / sc1 | 便宜，低频访问 |
| Standard SSD（`managed-csi`） | gp2 | 一般用途、开发测试 |
| Premium SSD（`managed-csi-premium`） | gp2 / io1 | 性能随容量增长 |
| **Premium SSD v2**（`managed-csi-premium-v2`） | **gp3** | 容量、IOPS、吞吐分别独立设置 |
| Ultra Disk | io2 Block Express | 最高 IOPS、最低延迟 |

相同点：都是 RWO，受实例的磁盘数量和吞吐上限约束，默认固定在单个可用区。
不同点：Azure 有 **ZRS 磁盘**（同步复制到 3 个可用区），Pod 跨区迁移时磁盘可以跟着走；EBS 没有直接对应，跨 AZ 只能用快照恢复。

### 文件服务

| | Azure Files | EFS | FSx for Windows |
|---|---|---|---|
| 协议 | **SMB 和 NFS 都支持**（NFS 需要 Premium） | 只支持 NFS | 只支持 SMB |
| 计费 | Standard 按用量；Premium 按预配容量 | 按用量，弹性 | 按预配容量 |
| 跨可用区 | LRS / ZRS 可选 | 默认 Regional（跨 AZ） | Multi-AZ 可选 |

一个 Azure Files 服务覆盖了 AWS 上 EFS 加 FSx for Windows 两个服务的场景。

### 怎么选

| 需求 | AWS | Azure |
|---|---|---|
| 数据库持久卷 | EBS gp3 | Premium SSD v2 或 Premium SSD |
| 多 Pod 共享的 Linux 文件 | EFS | Azure Files NFS（Premium） |
| Windows / SMB 共享 | FSx for Windows | Azure Files SMB |
| 大量文件、图片、备份 | S3 | Blob Storage |
