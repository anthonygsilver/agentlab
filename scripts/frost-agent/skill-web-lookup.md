# Web lookup: URLs that work from this sandbox

Pick the recipe that matches, call webfetch with the URL, read the value from the result, and answer with the URL as the source. If it fails or returns nothing useful, say so and try the next matching recipe. Never make up a value.

## Stock, ETF, index or crypto price (Yahoo Finance chart API, JSON)
https://query1.finance.yahoo.com/v8/finance/chart/SYMBOL?range=5d&interval=1d
- SYMBOL: SPY, AAPL, QQQ, BTC-USD, ETH-USD. Indexes start with ^, written %5E in the URL: %5EGSPC (S&P 500), %5EIXIC (Nasdaq).
- Daily closes: chart.result[0].indicators.quote[0].close (oldest first). Matching dates: chart.result[0].timestamp (Unix seconds).
- "Last close" = the last number in close that is not null. Live price: chart.result[0].meta.regularMarketPrice.
- Convert a Unix time with the shell tool: date -u -d @1795208404 +%F

## Facts about a topic (Wikipedia)
- Search: https://en.wikipedia.org/w/api.php?action=opensearch&search=YOUR+WORDS&limit=5&format=json
- Summary of one article: https://en.wikipedia.org/api/rest_v1/page/summary/Article_Title (spaces become _)

## Software versions
- GitHub latest release: https://api.github.com/repos/OWNER/REPO/releases/latest (field tag_name)
- Python package: https://pypi.org/pypi/PACKAGE/json (field info.version)
- npm package: https://registry.npmjs.org/PACKAGE/latest (field version)

## Security advisories
- One CVE: https://cveawg.mitre.org/api/cve/CVE-2024-3094 (description: containers.cna.descriptions[0].value)
- NVD details and CVSS score: https://services.nvd.nist.gov/rest/json/cves/2.0?cveId=CVE-2024-3094

## Weather and currency
- Weather: https://wttr.in/CITY?format=j1 (current_condition[0].temp_C)
- Exchange rates: https://open.er-api.com/v6/latest/USD (rates.EUR and so on)

## Any other web page
Fetch the page itself with webfetch (format markdown). If it is too long or the value is not there, look for an official API or data page and fetch that instead.
