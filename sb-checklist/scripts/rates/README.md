# Rate and code tables

`src/data/*.json` hold the official rate schedules the checklist uses to suggest drawback,
RoSCTL and RoDTEP rates by HSN (see `src/rates.js`), and the district codes it offers for the
Single Window DOO row (see `src/choices.js`). They were read from these sources on 08.10.2026:

| Table | Source | Notes |
|---|---|---|
| `drawback.json` | Drawback All Industry Rates, Notification 77/2023-Customs (N.T.) of 20.10.2023, [e-Gazette](https://egazette.gov.in/WriteReadData/2023/249626.pdf) | 2,732 tariff items. Read row by row from the table cells the gazette PDF draws (`dbkrows.mjs`); every rate and cap was compared with [AEPC's copy](https://www.aepcindia.com/system/files/Duty%20Drawback%20Rates%202023.pdf) (`build_dbk.py`): no differences. Later amendments up to 64/2026 seen change chapter 71 (jewellery) rates only; those are not filled in. Claimed as tariff item + `B`. |
| `rosctl.json` | RoSCTL rates, Ministry of Textiles notification 14/26/2016-IT (Vol.II) of 08.03.2019, Schedules 1 (State) and 2 (Central) | 499 items, keyed by drawback tariff item. The 2021 scheme notification keeps these rates and caps; the scheme was extended to 31.12.2026 at the same rates. Two copies of the gazette print give identical tables. |
| `rodtep.json` | DGFT Appendix 4R (DTA units) w.e.f. 10.10.2024, plus the tariff-item changes of Notifications 39/2024-25 (10.10.2024), 10/2025-26 (01.05.2025) and 15/2026-27 (01.05.2026) | 10,872 HSN lines. Two parsers agree on all 10,642 base lines. Appendix 4RE (AA/EOU/SEZ units) is not included. Notification 60/2025-26 (23.02.2026) halved rates and caps, but 66/2025-26 (23.03.2026) restored them from 23.02.2026; 74/2025-26 and 41/2026-27 continue the scheme to 31.12.2026 at these rates. 06/2026-27 changed one description only. |
| `districts.json` | Customs list of State and District codes, [JNCH Public Notice 22/2020, Annexure A](https://www.jawaharcustoms.gov.in/pdf/PN-2020/Annexure%20A%20-State%20and%20District%20Codes%20-%20reg..xlsx) | 725 districts in 37 states, by state code (07 = Delhi). |

## Refreshing

When a new schedule or amendment is notified, update the URLs in `refresh.sh` (and the change
list in `build_rodtep.py`), then:

```sh
npm install
scripts/rates/refresh.sh /tmp/rates-work
npm test
```

Check the script's output: row counts, "rate/cap disagreements 0" for the drawback schedule,
and no `WARN` lines from the RoDTEP changes. Update `RATE_SOURCES` in `src/rates.js` and the
known values in `test/rates.test.js` if rates changed.
