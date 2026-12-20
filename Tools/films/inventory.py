"""Sync Relay's exact local file manifest with stable private search IDs."""
import argparse
import json
import os
from search import directory as root, queue, save


def merge(fresh, prior, reserved=()):
    by_file={row["sha"]:row for row in prior}
    ids={row["id"] for row in prior}.union(reserved)
    cursor=max(ids,default=-1)+1
    order={row["sha"]:i for i,row in enumerate(prior)}
    if len({t['token'] for t in fresh}) != len(fresh):
        raise ValueError("Multiple editions share one record. Select the exact private edition first.")
    result=[]
    for item in fresh:
        old=by_file.get(item["sha"])
        if old and old['token']==item['token']:
            n=old['id']
        else:
            n=cursor
            cursor+=1
        result.append(dict(item,playable=True,id=n))
    return sorted(result,key=lambda row:order.get(row['sha'],len(prior)+row['index']))


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--write',action='store_true',help='Update the private preparation queue')
    args=p.parse_args()
    os.umask(0o077)
    manifest=root/'library.json'
    if not manifest.exists():
        raise SystemExit("Export the app inventory first with --check --film-inventory")
    fresh=json.loads(manifest.read_text())
    old=json.loads(queue.read_text()) if queue.exists() else []
    reserved=[int(x.stem) for x in (root/'search').glob('*.json') if x.stem.isdigit()]
    items=merge(fresh,old,reserved)
    change=len({r["id"] for r in items}-{r["id"] for r in old})
    print(len(items),"visible recordings,",change,"new searches,",sum(r["custom"] for r in items),"authored")
    if args.write:
        if queue.exists():
            save(root/'previous-tracks.json',old)
        save(queue,items)


if __name__=='__main__':main()
