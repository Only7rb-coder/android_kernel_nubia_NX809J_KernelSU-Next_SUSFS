#!/usr/bin/env bash
# Strict GKI KMI / ABI verification gate for NX809J android16-6.12 builds.
# Compares every exported symbol CRC in Module.symvers against the in-tree
# stock gki/aarch64/abi.stg (or legacy android/abi_gki_aarch64.stg) and verifies
# Kleaf's KMI symbol list check.
set -euo pipefail

KERNEL_WS="${1:?usage: abi_gate.sh <kernel_workspace> <report_dir>}"
REPORT_DIR="${2:?usage: abi_gate.sh <kernel_workspace> <report_dir>}"
ALLOW_MISSING_STG="${3:-}"

mkdir -p "$REPORT_DIR"

SYMVERS="$KERNEL_WS/bazel-bin/common/kernel_aarch64/Module.symvers"
if [ ! -s "$SYMVERS" ]; then
  SYMVERS="$(find -L "$KERNEL_WS/bazel-bin" -maxdepth 5 -name Module.symvers -type f -size +0 2>/dev/null | head -n1 || true)"
fi
if [ -z "${SYMVERS:-}" ] || [ ! -s "$SYMVERS" ]; then
  echo "ERROR: Module.symvers not found under $KERNEL_WS/bazel-bin — cannot verify KMI ABI." >&2
  exit 1
fi

STG=""
for pat in '*/gki/aarch64/abi.stg' 'abi_gki_aarch64.stg' 'abi.stg'; do
  STG="$(find -L "$KERNEL_WS/common" -maxdepth 6 \( -path "$pat" -o -name "$pat" \) ! -path '*microdroid*' -type f -size +0 2>/dev/null | head -n1 || true)"
  [ -n "$STG" ] && break
done

if [ -z "$STG" ]; then
  if [ "$ALLOW_MISSING_STG" = "--allow-missing-stg" ]; then
    echo "WARNING: No in-tree .stg ABI definition found under $KERNEL_WS/common; skipping CRC diff (--allow-missing-stg)." >&2
    printf 'ABI gate: UNVERIFIED (no .stg in tree)\n' > "$REPORT_DIR/abi-gate.txt"
    exit 0
  fi
  echo "ERROR: No in-tree .stg ABI definition found under $KERNEL_WS/common — refusing to ship unverified KMI." >&2
  exit 1
fi

echo "[*] ABI gate: symvers=$SYMVERS"
echo "[*] ABI gate: stock=$STG"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

awk -F'\t' 'NF>=2 && $1 ~ /^0x/ {print $2"\t"$1}' "$SYMVERS" \
  | perl -F'\t' -lane 'printf "%s\t0x%08x\n", $F[0], hex($F[1]) if @F >= 2' \
  | LC_ALL=C sort -u > "$TMP_DIR/ours.tsv"

awk '
  /^elf_symbol \{/ {insym=1; nm=""; crc=""; next}
  insym && /^[[:space:]]*name:[[:space:]]*"/ {nm=$0; sub(/.*name:[[:space:]]*"/, "", nm); sub(/".*/, "", nm); next}
  insym && /^[[:space:]]*crc:[[:space:]]*0x/ {crc=$2; next}
  insym && /^\}/ {if (nm != "" && crc != "") print nm"\t"crc; insym=0; next}
' "$STG" \
  | perl -F'\t' -lane 'printf "%s\t0x%08x\n", $F[0], hex($F[1]) if @F >= 2' \
  | LC_ALL=C sort -u > "$TMP_DIR/stock.tsv"

ours_count="$(wc -l < "$TMP_DIR/ours.tsv" | tr -d ' ')"
stock_count="$(wc -l < "$TMP_DIR/stock.tsv" | tr -d ' ')"
if [ "$stock_count" -eq 0 ]; then
  echo "ERROR: Parsed 0 KMI symbols from stock ABI file ($STG) — refusing fail-open pass." >&2
  exit 1
fi
if [ "$ours_count" -eq 0 ]; then
  echo "ERROR: Parsed 0 exported symbols from built Module.symvers ($SYMVERS) — refusing fail-open pass." >&2
  exit 1
fi

LC_ALL=C join -t $'\t' -1 1 -2 1 "$TMP_DIR/ours.tsv" "$TMP_DIR/stock.tsv" > "$TMP_DIR/joined.tsv"
compared="$(wc -l < "$TMP_DIR/joined.tsv" | tr -d ' ')"
awk -F'\t' '$2 != $3' "$TMP_DIR/joined.tsv" > "$TMP_DIR/drift.tsv"
drifted="$(wc -l < "$TMP_DIR/drift.tsv" | tr -d ' ')"

cut -f1 "$TMP_DIR/ours.tsv" | LC_ALL=C sort -u > "$TMP_DIR/ours_names.txt"
cut -f1 "$TMP_DIR/stock.tsv" | LC_ALL=C sort -u > "$TMP_DIR/stock_names.txt"
LC_ALL=C comm -13 "$TMP_DIR/ours_names.txt" "$TMP_DIR/stock_names.txt" > "$TMP_DIR/missing.txt"
missing="$(wc -l < "$TMP_DIR/missing.txt" | tr -d ' ')"

{
  echo "NX809J GKI 6.12 ABI Gate Report"
  echo "==============================="
  echo "Stock ABI file : $STG"
  echo "Built symvers  : $SYMVERS"
  echo "Symbols checked: $compared"
  echo "Missing symbols: $missing"
  echo "CRC mismatches : $drifted"
  if [ "$missing" -gt 0 ]; then
    echo ""
    echo "Missing stock KMI symbols (first 50):"
    head -n 50 "$TMP_DIR/missing.txt" | sed 's/^/  /'
  fi
  if [ "$drifted" -gt 0 ]; then
    echo ""
    echo "Drifting symbols:"
    awk -F'\t' '{printf "  %-48s ours=%s stock=%s\n", $1, $2, $3}' "$TMP_DIR/drift.tsv"
  fi
} > "$REPORT_DIR/abi-gate.txt"

cat "$REPORT_DIR/abi-gate.txt"

if [ "$compared" -eq 0 ] || [ "$drifted" -gt 0 ] || [ "$missing" -gt 0 ]; then
  echo "ERROR: ABI failure detected ($compared checked, $drifted CRC mismatch(es), $missing missing symbol(s))! Refusing to ship KMI-broken kernel." >&2
  exit 1
fi

VIOL="$(find -L "$KERNEL_WS/bazel-bin" -maxdepth 6 -name 'kernel_aarch64_kmi_symbol_list_violations_checked' -type f 2>/dev/null | head -n1 || true)"
if [ -n "$VIOL" ]; then
  if [ -s "$VIOL" ]; then
    echo "ERROR: KMI symbol list violations detected:" >&2
    cat "$VIOL" >&2
    exit 1
  fi
  echo "[+] KMI symbol list check: 0 violations"
  echo "KMI violations : 0" >> "$REPORT_DIR/abi-gate.txt"
fi

echo "[+] ABI gate PASSED ($compared symbols verified, 0 missing, 0 CRC mismatches)"
