# Scoate rezultatul JSON dintr-un răspuns salvat al instrumentului SQL (MCP Supabase), care îl învelește în text.
# Folosire: python3 extract.py <raspuns.txt> data/<nume>.json
import json, re, sys

raw = json.load(open(sys.argv[1]))['result']
m = re.search(r'<untrusted-data-[^>]+>\s*(\[.*\])\s*</untrusted-data', raw, re.S)
rows = json.loads(m.group(1))
json.dump(rows, open(sys.argv[2], 'w'))
print(sys.argv[2], len(rows), 'rânduri')
