#!/bin/bash

# RHOAI Model Registry and Catalog Setup Script
# This script enables Model Registry and Model Catalog on an existing RHOAI cluster

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_FILE="${SCRIPT_DIR}/setup.log"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Logging function
log() {
    echo -e "${BLUE}[$(date '+%Y-%m-%d %H:%M:%S')]${NC} $1" | tee -a "$LOG_FILE"
}

error() {
    echo -e "${RED}[ERROR]${NC} $1" | tee -a "$LOG_FILE"
    exit 1
}

success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1" | tee -a "$LOG_FILE"
}

warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1" | tee -a "$LOG_FILE"
}

# Check prerequisites
check_prerequisites() {
    log "Checking prerequisites..."
    
    # Check if oc is available
    if ! command -v oc &> /dev/null; then
        error "OpenShift CLI (oc) is not installed or not in PATH"
    fi
    
    # Check if connected to cluster
    if ! oc cluster-info &> /dev/null; then
        error "Not connected to OpenShift cluster. Please login first."
    fi
    
    # Check if RHOAI is installed
    if ! oc get dsc default-dsc &> /dev/null; then
        error "RHOAI DataScienceCluster not found. Please ensure RHOAI is installed."
    fi
    
    success "Prerequisites check passed"
}

# Create required namespace
create_namespaces() {
    log "Creating required namespaces..."
    
    if oc get namespace rhoai-model-registries &> /dev/null; then
        warning "Namespace rhoai-model-registries already exists"
    else
        oc create namespace rhoai-model-registries
        success "Created namespace rhoai-model-registries"
    fi
}

# Deploy MySQL databases
deploy_mysql() {
    log "Deploying MySQL databases for Model Registry..."
    
    oc apply -f "${SCRIPT_DIR}/mysql-db.yaml"
    
    log "Waiting for MySQL databases to be ready..."
    oc project test-database
    oc wait --for=condition=available deployment/model-registry-db --timeout=5m
    
    oc project test-database-2
    oc wait --for=condition=available deployment/model-registry-db --timeout=5m
    
    success "MySQL databases are ready"
}

# Enable Model Registry in DSC
enable_model_registry() {
    log "Enabling Model Registry component in DataScienceCluster..."
    
    oc patch dsc default-dsc --type='merge' -p='{"spec":{"components":{"modelregistry":{"managementState":"Managed","registriesNamespace":"rhoai-model-registries"}}}}'
    
    log "Waiting for DataScienceCluster to be ready..."
    oc wait --for=jsonpath='{.status.phase}'=Ready dsc/default-dsc --timeout=300s
    
    log "Waiting for Model Registry operator to be fully deployed..."
    # Wait for the model-registry-operator deployment to be available
    oc wait --for=condition=available deployment/model-registry-operator-controller-manager -n redhat-ods-applications --timeout=300s
    
    # Wait for the webhook service to have endpoints
    log "Waiting for Model Registry operator webhook to be ready..."
    local retries=0
    local max_retries=30
    while [[ $retries -lt $max_retries ]]; do
        if oc get endpoints model-registry-operator-webhook-service -n redhat-ods-applications &> /dev/null; then
            # Check if endpoints have addresses (without relying on jq)
            local endpoints_info
            endpoints_info=$(oc get endpoints model-registry-operator-webhook-service -n redhat-ods-applications -o jsonpath='{.subsets[0].addresses}' 2>/dev/null || echo "")
            if [[ "$endpoints_info" != "" && "$endpoints_info" != "null" && "$endpoints_info" != "[]" ]]; then
                success "Model Registry operator webhook is ready"
                break
            fi
        fi
        log "Waiting for Model Registry operator webhook endpoints... (attempt $((retries + 1))/$max_retries)"
        sleep 10
        ((retries++))
    done
    
    if [[ $retries -eq $max_retries ]]; then
        warning "Model Registry operator webhook may not be fully ready, but proceeding..."
        # Add an additional delay to be safe
        sleep 30
    fi
    
    success "Model Registry component enabled"
}

# Deploy Model Registry instances
deploy_model_registries() {
    log "Deploying Model Registry instances..."
    
    oc project rhoai-model-registries
    
    # Retry mechanism for ModelRegistry deployment
    local retries=0
    local max_retries=3
    while [[ $retries -lt $max_retries ]]; do
        log "Attempting to deploy ModelRegistry instances (attempt $((retries + 1))/$max_retries)..."
        
        if oc apply -f "${SCRIPT_DIR}/registry-rhoai.yaml"; then
            success "ModelRegistry instances deployed successfully"
            break
        else
            ((retries++))
            if [[ $retries -lt $max_retries ]]; then
                warning "Failed to deploy ModelRegistry instances, retrying in 30 seconds..."
                sleep 30
            else
                error "Failed to deploy ModelRegistry instances after $max_retries attempts"
            fi
        fi
    done
    
    log "Waiting for Model Registry instances to be ready..."
    oc wait --for=condition=available modelregistry.modelregistry.opendatahub.io/modelregistry-public --timeout=5m
    oc wait --for=condition=available modelregistry.modelregistry.opendatahub.io/modelregistry-public-2 --timeout=5m
    
    success "Model Registry instances are ready"
}

# Configure RBAC
configure_rbac() {
    log "Configuring RBAC..."
    
    oc apply -f "${SCRIPT_DIR}/rhods-admins.yaml"
    
    success "RBAC configuration applied"
}

# Configure TLS settings
configure_tls() {
    log "Configuring TLS settings for Model Controller..."
    
    oc set env deployment/odh-model-controller -n redhat-ods-applications MR_SKIP_TLS_VERIFY=true
    
    # Wait a moment for the deployment to update
    sleep 10
    
    success "TLS configuration applied"
}

# Deploy Model Catalog
deploy_model_catalog() {
    log "Deploying Model Catalog..."
    
    # Ensure model catalog is enabled in dashboard
    oc patch odhdashboardconfig.opendatahub.io odh-dashboard-config -n redhat-ods-applications --type merge -p '{"spec": {"dashboardConfig": {"disableModelCatalog": false}}}'
    
    # Apply model catalog resources
    oc apply -k "${SCRIPT_DIR}/model-catalog"
    
    # Restart dashboard to pick up new configuration
    log "Restarting dashboard to apply Model Catalog configuration..."
    oc rollout restart deployment/rhods-dashboard -n redhat-ods-applications
    oc rollout status deployment/rhods-dashboard -n redhat-ods-applications --timeout=300s
    
    success "Model Catalog deployed and dashboard restarted"
}

# Ensure Accelerator Profiles for GPU clusters
ensure_accelerator_profiles() {
    log "Checking and ensuring accelerator profiles for GPU support..."
    
    # Check if we have GPU nodes
    local gpu_nodes
    gpu_nodes=$(oc get nodes -l node-role.kubernetes.io/worker-gpu --no-headers | wc -l)
    
    if [[ "$gpu_nodes" -eq 0 ]]; then
        log "No GPU nodes detected, skipping accelerator profile setup"
        return 0
    fi
    
    log "Found $gpu_nodes GPU worker nodes, ensuring accelerator profiles..."
    
    # Ensure accelerator profiles are enabled in dashboard
    oc patch odhdashboardconfig.opendatahub.io odh-dashboard-config -n redhat-ods-applications --type merge -p '{"spec": {"dashboardConfig": {"disableAcceleratorProfiles": false}}}'
    
    # Create NVIDIA GPU accelerator profile if it doesn't exist
    if ! oc get acceleratorprofile nvidia-gpu -n redhat-ods-applications &> /dev/null; then
        log "Creating NVIDIA GPU accelerator profile..."
        cat << 'EOF' | oc apply -f -
apiVersion: dashboard.opendatahub.io/v1
kind: AcceleratorProfile
metadata:
  name: nvidia-gpu
  namespace: redhat-ods-applications
spec:
  displayName: "NVIDIA GPU"
  description: "NVIDIA GPU accelerator profile for GPU-enabled workloads"
  enabled: true
  identifier: "nvidia.com/gpu"
  tolerations:
  - effect: NoSchedule
    key: nvidia.com/gpu
    operator: Equal
    value: "True"
EOF
        success "Created NVIDIA GPU accelerator profile"
    else
        success "NVIDIA GPU accelerator profile already exists"
    fi
}

# Get Model Registry URL
get_registry_url() {
    log "Getting Model Registry URL..."
    
    local url
    url=$(oc get routes -n istio-system -l app.kubernetes.io/name=modelregistry-public -o jsonpath='{.items[0].status.ingress[0].host}' | grep -E ".*-rest.*" || echo "")
    
    if [[ -n "$url" ]]; then
        success "Model Registry REST API URL: https://$url"
    else
        warning "Could not retrieve Model Registry URL. Please check routes in istio-system namespace."
    fi
}

# Verify deployment
verify_deployment() {
    log "Verifying deployment..."
    
    # Check DSC status
    local dsc_status
    dsc_status=$(oc get dsc default-dsc -o jsonpath='{.status.components.modelregistry.managementState}')
    if [[ "$dsc_status" == "Managed" ]]; then
        success "✓ DataScienceCluster Model Registry: $dsc_status"
    else
        error "✗ DataScienceCluster Model Registry status: $dsc_status"
    fi
    
    # Check Model Registry instances
    local mr_count
    mr_count=$(oc get modelregistry -A --no-headers | wc -l)
    if [[ "$mr_count" -gt 0 ]]; then
        success "✓ Model Registry instances: $mr_count found"
        oc get modelregistry -A
    else
        error "✗ No Model Registry instances found"
    fi
    
    # Check Model Catalog ConfigMaps
    local catalog_cm
    catalog_cm=$(oc get configmap -n redhat-ods-applications | grep model-catalog-sources || echo "")
    if [[ -n "$catalog_cm" ]]; then
        success "✓ Model Catalog ConfigMap exists"
    else
        warning "✗ Model Catalog ConfigMap not found"
    fi
    
    success "Deployment verification completed"
}

# Main execution
main() {
    log "Starting RHOAI Model Registry and Catalog setup..."
    log "Script directory: $SCRIPT_DIR"
    log "Log file: $LOG_FILE"
    
    check_prerequisites
    create_namespaces
    deploy_mysql
    enable_model_registry
    deploy_model_registries
    configure_rbac
    configure_tls
    deploy_model_catalog
    ensure_accelerator_profiles
    get_registry_url
    verify_deployment
    
    echo ""
    success "🎉 RHOAI Model Registry and Catalog setup completed successfully!"
    echo ""
    log "Summary:"
    log "- Model Registry is enabled and running"
    log "- Model Catalog is populated with pre-configured models"
    log "- Dashboard integration is active"
    log "- RBAC is configured"
    log ""
    log "You can now:"
    log "1. Access the Model Registry tab in RHOAI dashboard"
    log "2. Browse models in the Model Catalog tab"
    log "3. Register your own models via API or dashboard"
    log ""
    log "For more information, check the log file: $LOG_FILE"
}

# Run main function
main "$@"