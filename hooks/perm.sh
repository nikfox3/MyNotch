#!/bin/sh
# MyNotch PermissionRequest hook. Logs the event, shows the request in the notch and waits up to 20s for Allow/Deny.
# No answer (or any problem) means no output and exit 0, so Claude's normal prompt appears as usual.
d="$HOME/Library/Application Support/MyNotch"
mkdir -p "$d/perm"
id="$$-$(date +%s)"
printf '%s' "$(cat)" | /usr/bin/python3 -I -c '
import json,sys,os,time
j=json.load(sys.stdin); d=os.path.expanduser("~/Library/Application Support/MyNotch")
tool=j.get("tool_name",""); ti=j.get("tool_input",{}) or {}
detail=ti.get("command") or ti.get("file_path") or ti.get("url") or json.dumps(ti)
detail=" ".join(str(detail).split())[:160]
sid=j.get("session_id",""); cwd=j.get("cwd","")
open(d+"/events.log","a").write("PermissionRequest\t%d\t%s\t%s\n"%(time.time(),sid,cwd))
if tool in ("AskUserQuestion","ExitPlanMode"): sys.exit(3)
print(tool); print(os.path.basename(cwd)); print(detail)
' > "$d/perm/$id.tmp" || { rm -f "$d/perm/$id.tmp"; exit 0; }
mv "$d/perm/$id.tmp" "$d/perm/$id.req"
i=0
while [ $i -lt 100 ]; do
  if [ -f "$d/perm/$id.resp" ]; then
    r=$(cat "$d/perm/$id.resp"); rm -f "$d/perm/$id.resp" "$d/perm/$id.req"
    if [ "$r" = allow ]; then
      printf '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}'
    else
      printf '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Denied from MyNotch"}}}'
    fi
    exit 0
  fi
  sleep 0.2; i=$((i+1))
done
rm -f "$d/perm/$id.req"
exit 0
