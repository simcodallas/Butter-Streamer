# Local stand-in for an AzuraCast live-DJ harbor.
# Username studio, password secret, mount "/", plain TCP, ICY enabled.
# This is not the production Rocket Radio server.

settings.harbor.bind_addrs := ["0.0.0.0"]
settings.log.level := 3
settings.log.stdout := true

def az_split_auth(login) =
  user = login.user
  pass = login.password
  # Liquidsoap's own Basic parser keeps only one colon, so "source" + "studio:secret"
  # arrives here as user=source, password=studio. Butter splits that pair before it
  # sends the header, and this check is what a connected DJ looks like afterwards.
  ok = (user == "studio" and pass == "secret")
    or ((user == "source" or user == "") and (pass == "studio,secret"))
  log("AUTH user=[" ^ user ^ "] pass=[" ^ pass ^ "] ok=" ^ string(ok))
  ok
end

live = input.harbor(
  "/",
  id="input_streamer",
  port=18005,
  auth=az_split_auth,
  icy=true,
  icy_metadata_charset="UTF-8",
  metadata_charset="UTF-8",
  buffer=1.0,
  max=5.0,
  on_connect=fun (headers) -> begin
    log("DJ connected")
    list.iter(fun (h) -> log("H " ^ fst(h) ^ "=" ^ snd(h)), headers)
  end,
  on_disconnect=fun () -> begin
    log("DJ disconnected — AutoDJ (blank) is back")
  end
)

live.on_metadata(fun (m) -> begin
  log("METADATA")
  list.iter(fun (kv) -> log("M " ^ fst(kv) ^ "=" ^ snd(kv)), m)
end)

radio = fallback(id="live_fallback", track_sensitive=false, [live, blank()])
output.dummy(radio)
