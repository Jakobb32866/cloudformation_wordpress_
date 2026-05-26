#!/bin/bash
# =============================================================================
# Project 3 - WordPress CloudFormation Deployment Script
# Kolejnosc tworzenia stackow jest wymagana ze wzgledu na zaleznosci (exports).
# =============================================================================

set -e  # Zatrzymaj przy bledzie

# ─── KONFIGURACJA (zmien przed uruchomieniem) ─────────────────────────────────
ENVIRONMENT="${1:-TEST}"            # TEST | DEVELOPER | PRODUCTION
REGION="${2:-us-east-1}"           # us-east-1 | us-west-2
PREFIX="wp-proj3"
KEY_PAIR_NAME="pro3key"      # <-- ZMIEN NA SWOJ KEY PAIR
DB_PASSWORD="YourSecurePass123!"   # <-- ZMIEN NA BEZPIECZNE HASLO
BASTION_CIDR="0.0.0.0/0"          # <-- Ogranicz do swojego IP w PRODUCTION

echo "=============================================="
echo "Deployment: $PREFIX | $ENVIRONMENT | $REGION"
echo "=============================================="

# ─── STACK 1: NETWORK ────────────────────────────────────────────────────────
echo ""
echo "[1/6] Tworzenie sieci VPC..."
aws cloudformation deploy \
  --template-file 01-network.yaml \
  --stack-name "${PREFIX}-network" \
  --region "$REGION" \
  --parameter-overrides \
    ProjectPrefix="$PREFIX" \
    Environment="$ENVIRONMENT" \
  --capabilities CAPABILITY_NAMED_IAM \
  --no-fail-on-empty-changeset

echo "✓ Stack 1/6: Network gotowy"

# ─── STACK 2: SECURITY GROUPS ────────────────────────────────────────────────
echo ""
echo "[2/6] Tworzenie Security Groups..."
aws cloudformation deploy \
  --template-file 02-security.yaml \
  --stack-name "${PREFIX}-security" \
  --region "$REGION" \
  --parameter-overrides \
    ProjectPrefix="$PREFIX" \
    BastionAllowedCidr="$BASTION_CIDR" \
  --no-fail-on-empty-changeset

echo "✓ Stack 2/6: Security Groups gotowe"

# ─── STACK 3: EFS ────────────────────────────────────────────────────────────
echo ""
echo "[3/6] Tworzenie EFS..."
aws cloudformation deploy \
  --template-file 03-efs.yaml \
  --stack-name "${PREFIX}-efs" \
  --region "$REGION" \
  --parameter-overrides \
    ProjectPrefix="$PREFIX" \
    Environment="$ENVIRONMENT" \
  --no-fail-on-empty-changeset

echo "✓ Stack 3/6: EFS gotowy"
echo "   Czekam 30s na propagacje EFS mount targets..."
sleep 30

# ─── STACK 4: DATABASE ───────────────────────────────────────────────────────
echo ""
echo "[4/6] Tworzenie bazy danych RDS (to moze zająć ~10 minut)..."
aws cloudformation deploy \
  --template-file 04-database.yaml \
  --stack-name "${PREFIX}-database" \
  --region "$REGION" \
  --parameter-overrides \
    ProjectPrefix="$PREFIX" \
    Environment="$ENVIRONMENT" \
    DBPassword="$DB_PASSWORD" \
  --no-fail-on-empty-changeset

echo "✓ Stack 4/6: Database gotowa"

# ─── STACK 5: BASTION ────────────────────────────────────────────────────────
echo ""
echo "[5/6] Tworzenie Bastion Hosts..."
aws cloudformation deploy \
  --template-file 05-bastion.yaml \
  --stack-name "${PREFIX}-bastion" \
  --region "$REGION" \
  --parameter-overrides \
    ProjectPrefix="$PREFIX" \
    Environment="$ENVIRONMENT" \
    KeyPairName="$KEY_PAIR_NAME" \
  --capabilities CAPABILITY_NAMED_IAM \
  --no-fail-on-empty-changeset

echo "✓ Stack 5/6: Bastion gotowy"

# ─── STACK 6: APPLICATION ────────────────────────────────────────────────────
echo ""
echo "[6/6] Tworzenie ALB + ASG + WordPress..."
aws cloudformation deploy \
  --template-file 06-application.yaml \
  --stack-name "${PREFIX}-application" \
  --region "$REGION" \
  --parameter-overrides \
    ProjectPrefix="$PREFIX" \
    Environment="$ENVIRONMENT" \
    KeyPairName="$KEY_PAIR_NAME" \
    DBPassword="$DB_PASSWORD" \
  --capabilities CAPABILITY_NAMED_IAM \
  --no-fail-on-empty-changeset

echo "✓ Stack 6/6: Application gotowa"

# ─── PODSUMOWANIE ────────────────────────────────────────────────────────────
echo ""
echo "=============================================="
echo "DEPLOYMENT ZAKOŃCZONY POMYŚLNIE!"
echo "=============================================="

WP_URL=$(aws cloudformation describe-stacks \
  --stack-name "${PREFIX}-application" \
  --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='WordPressURL'].OutputValue" \
  --output text)

BASTION_IP=$(aws cloudformation describe-stacks \
  --stack-name "${PREFIX}-bastion" \
  --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='BastionPublicIP1'].OutputValue" \
  --output text)

echo ""
echo "WordPress URL:  $WP_URL"
echo "Bastion SSH:    ssh -i ${KEY_PAIR_NAME}.pem ec2-user@${BASTION_IP}"
echo ""
echo "Uwaga: WordPress moze byc gotowy po ~5 minutach (instalacja w tle)."

# ─── USUWANIE (cleanup) ───────────────────────────────────────────────────────
cleanup() {
  echo ""
  echo "Usuwanie stackow (odwrotna kolejnosc)..."
  for STACK in application bastion database efs security network; do
    echo "Usuwam: ${PREFIX}-${STACK}"
    aws cloudformation delete-stack \
      --stack-name "${PREFIX}-${STACK}" \
      --region "$REGION"
    aws cloudformation wait stack-delete-complete \
      --stack-name "${PREFIX}-${STACK}" \
      --region "$REGION"
    echo "✓ Usunieto: ${PREFIX}-${STACK}"
  done
  echo "Wszystkie zasoby usuniete."
}

# Odkomentuj ponizej aby uruchomic cleanup:
# cleanup
