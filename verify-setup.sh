#!/bin/bash

# RHOAI Model Registry and Catalog Verification Script

set -euo pipefail

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Check functions
check_mark="✓"
cross_mark="✗"

echo -e "${BLUE}===============================================${NC}"
echo -e "${BLUE}  RHOAI Model Registry & Catalog Verification${NC}"
echo -e "${BLUE}===============================================${NC}"
echo

# Check if connected to cluster
echo -e "${BLUE}Checking cluster connection...${NC}"
if oc cluster-info &> /dev/null; then
    echo -e "${GREEN}${check_mark} Connected to OpenShift cluster${NC}"
    cluster_info=$(oc cluster-info | head -1)
    echo "  $cluster_info"
else
    echo -e "${RED}${cross_mark} Not connected to OpenShift cluster${NC}"
    exit 1
fi
echo

# Check RHOAI installation
echo -e "${BLUE}Checking RHOAI installation...${NC}"
if oc get dsc default-dsc &> /dev/null; then
    dsc_phase=$(oc get dsc default-dsc -o jsonpath='{.status.phase}')
    dsc_version=$(oc get dsc default-dsc -o jsonpath='{.status.release.version}')
    echo -e "${GREEN}${check_mark} RHOAI DataScienceCluster found${NC}"
    echo "  Phase: $dsc_phase"
    echo "  Version: $dsc_version"
else
    echo -e "${RED}${cross_mark} RHOAI DataScienceCluster not found${NC}"
    exit 1
fi
echo

# Check Model Registry component
echo -e "${BLUE}Checking Model Registry component...${NC}"
mr_status=$(oc get dsc default-dsc -o jsonpath='{.status.components.modelregistry.managementState}' 2>/dev/null || echo "Not found")
if [[ "$mr_status" == "Managed" ]]; then
    echo -e "${GREEN}${check_mark} Model Registry component: $mr_status${NC}"
else
    echo -e "${RED}${cross_mark} Model Registry component: $mr_status${NC}"
fi
echo

# Check required namespaces
echo -e "${BLUE}Checking required namespaces...${NC}"
required_ns=("redhat-ods-applications" "redhat-ods-operator" "rhoai-model-registries" "test-database" "test-database-2" "istio-system")

for ns in "${required_ns[@]}"; do
    if oc get namespace "$ns" &> /dev/null; then
        echo -e "${GREEN}${check_mark} Namespace: $ns${NC}"
    else
        echo -e "${RED}${cross_mark} Namespace: $ns${NC}"
    fi
done
echo

# Check MySQL databases
echo -e "${BLUE}Checking MySQL databases...${NC}"
for db_ns in "test-database" "test-database-2"; do
    if oc get deployment model-registry-db -n "$db_ns" &> /dev/null; then
        db_status=$(oc get deployment model-registry-db -n "$db_ns" -o jsonpath='{.status.conditions[?(@.type=="Available")].status}')
        if [[ "$db_status" == "True" ]]; then
            echo -e "${GREEN}${check_mark} MySQL database in $db_ns: Available${NC}"
        else
            echo -e "${YELLOW}${cross_mark} MySQL database in $db_ns: Not Available${NC}"
        fi
    else
        echo -e "${RED}${cross_mark} MySQL database in $db_ns: Not found${NC}"
    fi
done
echo

# Check Model Registry instances
echo -e "${BLUE}Checking Model Registry instances...${NC}"
mr_instances=$(oc get modelregistry -A --no-headers 2>/dev/null | wc -l)
if [[ "$mr_instances" -gt 0 ]]; then
    echo -e "${GREEN}${check_mark} Model Registry instances found: $mr_instances${NC}"
    oc get modelregistry -A
else
    echo -e "${RED}${cross_mark} No Model Registry instances found${NC}"
fi
echo

# Check Model Registry routes
echo -e "${BLUE}Checking Model Registry routes...${NC}"
mr_routes=$(oc get routes -n istio-system -l app.kubernetes.io/name=modelregistry-public --no-headers 2>/dev/null | wc -l)
if [[ "$mr_routes" -gt 0 ]]; then
    echo -e "${GREEN}${check_mark} Model Registry routes found: $mr_routes${NC}"
    rest_url=$(oc get routes -n istio-system -l app.kubernetes.io/name=modelregistry-public -o jsonpath='{.items[0].status.ingress[0].host}' 2>/dev/null | grep -E ".*-rest.*" || echo "")
    if [[ -n "$rest_url" ]]; then
        echo -e "${GREEN}  REST API URL: https://$rest_url${NC}"
    fi
else
    echo -e "${YELLOW}${cross_mark} No Model Registry routes found${NC}"
fi
echo

# Check Model Catalog configuration
echo -e "${BLUE}Checking Model Catalog configuration...${NC}"
catalog_cm=$(oc get configmap model-catalog-sources -n redhat-ods-applications --no-headers 2>/dev/null | wc -l)
if [[ "$catalog_cm" -gt 0 ]]; then
    echo -e "${GREEN}${check_mark} Model Catalog ConfigMap found${NC}"
else
    echo -e "${RED}${cross_mark} Model Catalog ConfigMap not found${NC}"
fi

# Check dashboard configuration
dashboard_config=$(oc get odhdashboardconfig odh-dashboard-config -n redhat-ods-applications -o jsonpath='{.spec.dashboardConfig.disableModelCatalog}' 2>/dev/null || echo "true")
if [[ "$dashboard_config" == "false" ]]; then
    echo -e "${GREEN}${check_mark} Model Catalog enabled in dashboard${NC}"
else
    echo -e "${YELLOW}${cross_mark} Model Catalog disabled in dashboard${NC}"
fi
echo

# Check RBAC
echo -e "${BLUE}Checking RBAC configuration...${NC}"
if oc get group rhods-admins &> /dev/null; then
    echo -e "${GREEN}${check_mark} RHODS admins group found${NC}"
    admin_users=$(oc get group rhods-admins -o jsonpath='{.users}' | wc -w)
    echo "  Admin users: $admin_users"
else
    echo -e "${RED}${cross_mark} RHODS admins group not found${NC}"
fi
echo

# Check dashboard deployment
echo -e "${BLUE}Checking dashboard deployment...${NC}"
dashboard_status=$(oc get deployment rhods-dashboard -n redhat-ods-applications -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' 2>/dev/null || echo "Unknown")
if [[ "$dashboard_status" == "True" ]]; then
    echo -e "${GREEN}${check_mark} RHODS dashboard: Available${NC}"
else
    echo -e "${YELLOW}${cross_mark} RHODS dashboard: $dashboard_status${NC}"
fi

dashboard_url=$(oc get route rhods-dashboard -n redhat-ods-applications -o jsonpath='{.status.ingress[0].host}' 2>/dev/null || echo "")
if [[ -n "$dashboard_url" ]]; then
    echo -e "${GREEN}  Dashboard URL: https://$dashboard_url${NC}"
fi
echo

# Check Accelerator Profiles (for GPU clusters)
echo -e "${BLUE}Checking Accelerator Profiles...${NC}"
gpu_nodes=$(oc get nodes -l node-role.kubernetes.io/worker-gpu --no-headers 2>/dev/null | wc -l)
if [[ "$gpu_nodes" -gt 0 ]]; then
    echo -e "${GREEN}${check_mark} GPU nodes detected: $gpu_nodes${NC}"
    
    # Check if accelerator profiles are enabled
    accel_disabled=$(oc get odhdashboardconfig odh-dashboard-config -n redhat-ods-applications -o jsonpath='{.spec.dashboardConfig.disableAcceleratorProfiles}' 2>/dev/null || echo "true")
    if [[ "$accel_disabled" == "false" ]]; then
        echo -e "${GREEN}${check_mark} Accelerator profiles enabled in dashboard${NC}"
    else
        echo -e "${RED}${cross_mark} Accelerator profiles disabled in dashboard${NC}"
    fi
    
    # Check NVIDIA GPU accelerator profile
    if oc get acceleratorprofile nvidia-gpu -n redhat-ods-applications &> /dev/null; then
        echo -e "${GREEN}${check_mark} NVIDIA GPU accelerator profile found${NC}"
        profile_tolerations=$(oc get acceleratorprofile nvidia-gpu -n redhat-ods-applications -o jsonpath='{.spec.tolerations[0].key}' 2>/dev/null || echo "")
        if [[ "$profile_tolerations" == "nvidia.com/gpu" ]]; then
            echo -e "${GREEN}  ✓ GPU tolerations configured correctly${NC}"
        else
            echo -e "${YELLOW}  ⚠ GPU tolerations may need verification${NC}"
        fi
    else
        echo -e "${RED}${cross_mark} NVIDIA GPU accelerator profile not found${NC}"
        echo -e "${YELLOW}  Run: ./ensure-accelerator-profiles.sh to create it${NC}"
    fi
else
    echo -e "${YELLOW}${cross_mark} No GPU nodes detected${NC}"
    echo "  Accelerator profiles not needed for CPU-only clusters"
fi
echo

# Summary
echo -e "${BLUE}===============================================${NC}"
echo -e "${BLUE}                    SUMMARY${NC}"
echo -e "${BLUE}===============================================${NC}"

if [[ "$mr_status" == "Managed" && "$mr_instances" -gt 0 && "$catalog_cm" -gt 0 ]]; then
    echo -e "${GREEN}🎉 Model Registry and Catalog setup appears to be working correctly!${NC}"
    echo
    echo -e "${GREEN}Next steps:${NC}"
    echo "1. Access the RHOAI dashboard"
    echo "2. Navigate to the 'Model registry' tab to register your models"
    echo "3. Browse the 'Model catalog' tab for pre-configured models"
    echo "4. Use the REST API for programmatic access"
else
    echo -e "${YELLOW}⚠️  Some components may need attention. Review the details above.${NC}"
    echo
    echo -e "${YELLOW}Troubleshooting tips:${NC}"
    echo "1. Check the setup script logs: setup.log"
    echo "2. Verify all pods are running: oc get pods -A | grep -E '(model-registry|mysql)'"
    echo "3. Check events: oc get events -A --sort-by='.lastTimestamp'"
fi
echo