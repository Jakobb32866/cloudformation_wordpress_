# Projekt 3 – WordPress Automatic Installation (CloudFormation)
**PCO2526 | PJATK | CloudFormation Multi-Stack Architecture**

---

## Struktura stacków i kolejność wdrożenia

Instalacja podzielona na **6 stacków** z zależnościami przez `Fn::ImportValue` / `Exports`.
Każdy stack eksportuje swoje zasoby, a kolejne je importują – wymusza to prawidłową kolejność.

```
01-network     →  02-security  →  03-efs
                                     ↓
                              04-database
                                     ↓
                              05-bastion
                                     ↓
                              06-application (ALB + ASG + Launch Template)
```

| Kolejność | Stack | Opis | Zależności |
|---|---|---|---|
| 1 | `01-network.yaml` | VPC, podsieci, IGW, NAT, routing | — |
| 2 | `02-security.yaml` | Security Groups (5 grup) | VPC ID |
| 3 | `03-efs.yaml` | EFS FileSystem + Mount Targets | Podsieci, EFS SG |
| 4 | `04-database.yaml` | RDS MySQL + Secrets Manager | Podsieci DB, DB SG |
| 5 | `05-bastion.yaml` | Bastion Hosts (1 lub 2) | Podsieci public, Bastion SG |
| 6 | `06-application.yaml` | Launch Template, ALB, ASG | Wszystkie powyższe |

---

## 1. VPC (10 pkt)

**Adresacja:** `10.1.0.0/16`, podsieci z maską `/24`

| Podsieć | CIDR | Tier | AZ |
|---|---|---|---|
| public-az1 | 10.1.1.0/24 | Bastion + ALB | AZ1 |
| public-az2 | 10.1.2.0/24 | Bastion + ALB | AZ2 |
| private-app-az1 | 10.1.11.0/24 | WordPress EC2 | AZ1 |
| private-app-az2 | 10.1.12.0/24 | WordPress EC2 | AZ2 |
| private-db-az1 | 10.1.21.0/24 | RDS | AZ1 |
| private-db-az2 | 10.1.22.0/24 | RDS | AZ2 |

**Dostęp z Internetu:** Internet Gateway → ALB (w public subnets) → WordPress EC2 (private).
WordPress nie ma publicznego IP – dostęp tylko przez ALB.

**Dostęp prywatnych sieci do Internetu:** NAT Gateway w public subnet.
- TEST/DEVELOPER: 1 NAT GW (kompromis koszt/dostępność)
- PRODUCTION: 2 NAT GW (jeden w każdej AZ) → brak SPOF przy awarii AZ

**Multi-region:** Podsieci tworzone dynamicznie `!Select [n, !GetAZs '']` – działa w obu regionach bez hardcodu nazw AZ.

---

## 2. Bastion Hosts (5 pkt)

- Umieszczone w **publicznych podsieciach** z Elastic IP
- Dostęp SSH ograniczony do `BastionAllowedCidr` (domyślnie 0.0.0.0/0, w PRODUCTION ustawić na IP admina)
- Egress: SSH, HTTP, HTTPS, ICMP, MySQL – tylko do zasobów VPC (10.1.0.0/16)
- IAM Role z **EC2 Instance Connect** → SSH bez zarządzania kluczami przez przeglądarkę
- PRODUCTION: 2 Bastiony (AZ1 + AZ2) dla HA
- TEST/DEVELOPER: 1 Bastion (redukcja kosztów)

```bash
# SSH przez Bastion do prywatnej instancji WordPress:
ssh -i klucz.pem -J ec2-user@<BASTION_IP> ec2-user@<PRYWATNY_IP_WORDPRESS>
```

---

## 3. Elastic File System (10 pkt)

**Uzasadnienie:** WordPress w ASG wymaga współdzielonych plików (wp-content, wp-config.php, themes, plugins, uploads). Bez EFS każda instancja miałaby własną kopię – pliki uploadowane na jednej instancji nie byłyby widoczne na innych.

- **Szyfrowanie:** at-rest (KMS managed key)
- **Mount Targets w obu AZ** → dostępność przy awarii jednej AZ
- **Access Point** z POSIX uid/gid 48 (apache user)
- **Lifecycle Policy:** pliki nieużywane >30 dni → EFS-IA (tańsza warstwa)
- Montowanie z `-o tls` → szyfrowanie in-transit
- **Lock file mechanism** (`mkdir` na NFS jest atomowe) → WordPress instalowany tylko raz, mimo równoległego startu wielu instancji

---

## 4. WordPress Image (5 pkt)

**Rozwiązanie:** Launch Template z UserData – automatyczna instalacja przy pierwszym uruchomieniu.

**AMI:** Amazon Linux 2023 pobierane dynamicznie z SSM Parameter Store:
```
{{resolve:ssm:/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64}}
```
Działa w obu regionach bez zmiany template'u.

**UserData wykonuje:**
1. Aktualizacja systemu (`dnf update`)
2. Instalacja Apache, PHP 8.x, amazon-efs-utils
3. Montowanie EFS (retry loop z 15 próbami)
4. Instalacja WordPress (tylko pierwsza instancja – lock przez `mkdir` na EFS)
5. Konfiguracja `wp-config.php` (dane DB z Secrets Manager)
6. Konfiguracja Apache + `.htaccess`
7. Endpoint `/health` dla ALB health check

**Uwaga:** W środowisku produkcyjnym zalecanym podejściem jest EC2 Image Builder – tworzenie gotowego AMI z preinstalowanym WordPress, co skraca czas cold-start instancji.

---

## 5. Database (10 pkt)

| Środowisko | Typ instancji | Multi-AZ | Backup |
|---|---|---|---|
| TEST | db.t3.micro |  Single | 1 dzień |
| DEVELOPER | db.t3.small |  Single | 3 dni |
| PRODUCTION | db.t3.medium |  Multi-AZ | 7 dni |

- **Engine:** MySQL 8.0 (kompatybilny z WordPress 6.x)
- **Storage:** gp3 (lepsza wydajność niż gp2 przy tym samym koszcie)
- **Szyfrowanie:** at-rest (`StorageEncrypted: true`)
- **PubliclyAccessible: false** → dostępna tylko z VPC
- **Secrets Manager:** hasło przechowywane bezpiecznie, EC2 odczytuje przez IAM Role
- **Multi-AZ PRODUCTION:** synchroniczna replikacja do standby w drugiej AZ, automatyczny failover <2 min

---

## 6. Application Load Balancer (10 pkt)

- **Scheme:** internet-facing (w publicznych podsieciach obu AZ)
- **Health Check:** `GET /health` → HTTP 200 (plik stworzony przez UserData)
- **Stickiness:** lb_cookie, 24h – sesja użytkownika zawsze trafia do tej samej instancji (ważne dla WordPress logged-in sessions)
- Ruch kierowany **tylko do zdrowych instancji** (HealthCheckType: ELB w ASG)
- Graceful period 300s – nowe instancje dostają czas na instalację przed health checkiem
- `drop_invalid_header_fields: true` – ochrona przed HTTP request smuggling

---

## 7. Autoscaling Group (10 pkt)

| Środowisko | Min | Max | CPU target |
|---|---|---|---|
| TEST | 1 | 3 | 50% (dynamic) |
| DEVELOPER | 2 | 3 | 60% |
| PRODUCTION | 2 | 6 | 70% |

- **Polityka:** Target Tracking CPU Utilization (prostsze niż Step Scaling, automatycznie reaguje)
- PRODUCTION min=2 → zawsze co najmniej 1 instancja na AZ (redundancja)
- Scale-out cooldown: 120s (szybkie reagowanie na spike)
- Scale-in cooldown: 300s (zapobiega flapping)
- CloudWatch Alarm dla CPU > 80% (alerty)

---

## 8. Security / Design / SG (10 pkt)

### Analiza ruchu i minimalne uprawnienia (least privilege):

```
Internet ──80,443──→ ALB SG
ALB SG   ──80──────→ WordPress SG
Bastion SG ──22,ICMP──→ WordPress SG
WordPress SG ──2049──→ EFS SG (NFS)
WordPress SG ──3306──→ DB SG (MySQL)
Bastion SG  ──3306──→ DB SG (administracja DBA)
```

### Security Group Egress (ograniczone do minimum):
| SG | Egress |
|---|---|
| Bastion | SSH/HTTP/HTTPS/ICMP/MySQL → 10.1.0.0/16 tylko |
| ALB | HTTP 80 → podsieci app (10.1.11/12.0/24) tylko |
| WordPress | NFS 2049 + MySQL 3306 → VPC; HTTP/S → internet (aktualizacje) |
| EFS | NFS 2049 odpowiedzi (minimalny) |
| DB | Brak egress (RDS nie inicjuje połączeń) |

### Dodatkowe zabezpieczenia:
- **IMDSv2 obowiązkowe** (`HttpTokens: required`) – ochrona przed SSRF
- **Szyfrowanie EBS** na instancjach WordPress
- **Szyfrowanie EFS** in-transit (TLS) i at-rest
- **Szyfrowanie RDS** at-rest
- **Hasła w Secrets Manager** (nie w parametrach stack'a/env variables)
- **IAM Roles** zamiast kluczy dostępu
- Infrastruktura **izolowana we własnym VPC** (projekt 4. wymaganie)

---

## 9. Environment Recognition (15 pkt)

Implementacja przez **Mappings + Conditions + Parameters**:

```yaml
# Jeden parametr steruje całą konfiguracją:
Environment: TEST | DEVELOPER | PRODUCTION

# Mappings automatycznie dobierają:
- Typ instancji EC2
- Typ instancji RDS
- Min/Max ASG
- Multi-AZ RDS
- Liczba NAT GW
- Liczba Bastion Hosts
- Retencja backupów
```

Użytkownik podaje **tylko 2 parametry obowiązkowe** (Environment + KeyPairName). Wszystko inne jest automatyczne.

---

## 10. Multi-Region Support (15 pkt)

Template'y działają bez modyfikacji w `us-east-2` i `us-west-2` dzięki:

| Mechanizm | Zastosowanie |
|---|---|
| `!GetAZs ''` | AZ pobierane dynamicznie per region |
| SSM Parameter Store dla AMI | `{{resolve:ssm:/aws/service/ami-amazon-linux-latest/...}}` – najnowszy AL2023 w danym regionie |
| `${AWS::Region}` w EFS DNS | Automatyczny region w nazwie DNS |
| Bez hardcodu region-specific ARN | Wszystkie ARN generowane przez CloudFormation |

```bash
# Deployment w us-east-2:
./deploy.sh PRODUCTION us-east-2

# Deployment w us-west-2 (te same pliki, inny region):
./deploy.sh PRODUCTION us-west-2
```

---

## Szybki start

```bash
# 1. Sklonuj/pobierz pliki cloudformation/
# 2. Edytuj deploy.sh: KEY_PAIR_NAME i DB_PASSWORD
# 3. Upewnij się, że masz skonfigurowane AWS CLI

./deploy.sh TEST us-east-2
# lub
./deploy.sh PRODUCTION us-east-2
```

Deployment PRODUCTION trwa ~15 minut (głównie RDS Multi-AZ).
