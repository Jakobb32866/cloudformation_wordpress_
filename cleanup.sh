#!/bin/bash
# =============================================================================
# Project 3 - Cleanup Script
# Usuwa wszystkie stacki w odwrotnej kolejnosci niz tworzenie.
# Uzycie: ./cleanup.sh [REGION]
# Przyklad: ./cleanup.sh us-east-1
# =============================================================================

set -e

REGION="${1:-us-east-1}"
PREFIX="wp-proj3"

echo "=============================================="
echo "CLEANUP: $PREFIX | $REGION"
echo "Usuniete zostana WSZYSTKIE stacki projektu!"
echo "=============================================="
echo ""
read -p "Czy na pewno chcesz usunac wszystkie zasoby? (tak/nie): " CONFIRM

if [ "$CONFIRM" != "tak" ]; then
  echo "Anulowano."
  exit 0
fi

echo ""
for STACK in application bastion database efs security network; do
  echo "Usuwam: ${PREFIX}-${STACK}..."
  aws cloudformation delete-stack \
    --stack-name "${PREFIX}-${STACK}" \
    --region "$REGION"
  aws cloudformation wait stack-delete-complete \
    --stack-name "${PREFIX}-${STACK}" \
    --region "$REGION"
  echo "✓ Usunieto: ${PREFIX}-${STACK}"
done

echo ""
echo "=============================================="
echo "Wszystkie zasoby usuniete. Koszty zatrzymane."
echo "=============================================="
