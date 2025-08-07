# RHOAI Model Registry and Catalog Setup

This directory contains an automated setup script and all necessary configurations to enable Model Registry and Model Catalog on an existing Red Hat Trusted Application Pipeline Cluster with Red Hat OpenShift AI (RHOAI) enabled.

_Note: This solution is based on the [odh-kubeflow-model-registry-setup](https://github.com/redhat-ai-dev/odh-kubeflow-model-registry-setup) repository._

## Quick Start

1. **Login to your OpenShift cluster:**
   ```bash
   oc login <your-cluster-url>
   ```

2. **Run the automated setup:**
   ```bash
   chmod +x setup-rhoai-model-registry.sh
   ./setup-rhoai-model-registry.sh
   ```

3. **Access the RHOAI Dashboard:**
   - Navigate to the RHOAI dashboard
   - Check the "Model registry" tab for your registered models
   - Browse the "Model catalog" tab for pre-configured community models

## What This Setup Does

### Model Registry Infrastructure
- Creates `rhoai-model-registries` namespace
- Deploys MySQL databases (`test-database`, `test-database-2`) for metadata storage
- Enables Model Registry component in DataScienceCluster
- Deploys ModelRegistry instances with Istio integration
- Configures proper authentication with `redhat-ods-applications-auth-provider`

### Model Catalog
- Downloads and applies model catalog resources from ODH dashboard
- Creates ConfigMaps with pre-configured community models
- Sets up proper RBAC for model catalog access
- Enables model catalog in dashboard configuration

### Security & Access
- Configures RBAC with `rhods-admins` group
- Sets up proper TLS configuration
- Integrates with existing Service Mesh authentication
