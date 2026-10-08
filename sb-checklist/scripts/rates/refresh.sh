#!/bin/sh
# Rebuild src/data/{drawback,rosctl,rodtep,districts}.json from the official sources.
# usage: scripts/rates/refresh.sh <empty work directory>
# Needs curl, pdftotext (poppler), python3 with openpyxl, and node (run `npm install` first for pdfjs-dist).
# Some government sites send an incomplete certificate chain; if curl fails with "unable to get
# local issuer certificate", complete the chain from the certificate's AIA link and pass it with
# CURL_CA=<bundle.pem>. Never turn certificate checks off.
set -eu
work=$1
here=$(cd "$(dirname "$0")" && pwd)
data="$here/../../src/data"
mkdir -p "$work"
get() { curl -sS -m 300 -A "Mozilla/5.0" ${CURL_CA:+--cacert "$CURL_CA"} -o "$work/$1" "$2"; }

# Drawback All Industry Rates: Notification 77/2023-Customs (N.T.) (e-Gazette) and AEPC's copy
get dbk-gazette.pdf 'https://egazette.gov.in/WriteReadData/2023/249626.pdf'
get dbk-aepc.pdf 'https://www.aepcindia.com/system/files/Duty%20Drawback%20Rates%202023.pdf'
# RoSCTL rates: Ministry of Textiles notification 14/26/2016-IT (Vol.II) of 08.03.2019 (gazette print)
get rosctl.pdf 'https://taxguru.in/wp-content/uploads/2019/08/Rates-of-rebate-under-RoSCTL-Notification.pdf'
# RoDTEP Appendix 4R and its tariff-item changes (DGFT, Regulations > RoDTEP)
get app4r.pdf 'https://content.dgft.gov.in/Website/Appendix+4R+wef+10th+October+2024.pdf'
get n39-annex.pdf 'https://content.dgft.gov.in/Website/Annexure%20to%20Notification%20No.%2039.pdf'
get changes-2025.pdf 'https://content.dgft.gov.in/Website/dgftprod/a56241f4-bcf6-4bc4-99c1-70051f7c19eb/Changes%20in%20Tariff%20Items%20under%20RoDTEP%20Schedule%204R%20and%204RE%20consequent%20to%20the%20amendment%20of%20the%20First%20Schedule%20to%20the%20Customs%20Tariff%20Act.pdf'
get changes-2026.pdf 'https://content.dgft.gov.in/Changes+to+be+made+in+Appendix+4R+and+Appendix+4RE.pdf'
# District of origin codes (JNCH Public Notice 22/2020, Annexure A)
get districts.xlsx 'https://www.jawaharcustoms.gov.in/pdf/PN-2020/Annexure%20A%20-State%20and%20District%20Codes%20-%20reg..xlsx'

pdftotext -layout "$work/dbk-aepc.pdf" "$work/dbk-aepc.txt"
pdftotext -layout "$work/rosctl.pdf" "$work/rosctl.txt"
pdftotext -layout "$work/app4r.pdf" "$work/app4r-2024.txt"
pdftotext -layout "$work/n39-annex.pdf" "$work/n39-annex.txt"
pdftotext -layout "$work/changes-2025.pdf" "$work/changes-2025.txt"
pdftotext -layout "$work/changes-2026.pdf" "$work/changes-2026.txt"

# drawback: the English schedule is pages 155-256 of the gazette (Hindi comes first); check
# the page range when the source changes. Every rate and cap is compared with AEPC's copy.
node "$here/dbkrows.mjs" "$work/dbk-gazette.pdf" 155 256 "$work/dbk-rows.json"
python3 -I "$here/build_dbk.py" "$work/dbk-rows.json" "$work/dbk-aepc.txt" "$work/dbk.json"
python3 -I - "$work/dbk.json" "$data/drawback.json" <<'PY'
import json, sys
rows = json.load(open(sys.argv[1]))
json.dump({e['item']: [e['desc'], e['unit'], e['rate'], e['cap']] for e in rows}, open(sys.argv[2], 'w'), ensure_ascii=False, separators=(',', ':'))
PY
python3 -I "$here/build_rosctl.py" "$work/rosctl.txt" "$data/rosctl.json"
python3 -I "$here/build_rodtep.py" "$here/parse4r.py" "$work" "$data/rodtep.json"
python3 -I "$here/build_districts.py" "$work/districts.xlsx" "$data/districts.json"   # needs openpyxl
echo "Tables written to $data. Run npm test: test/rates.test.js checks known values."
