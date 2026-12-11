// Cmd-click a file link or path: the old Herdr plugin's script decides (code → its repo's Cursor window, folder →
// Cursor, images/PDF → Preview, HTML → browser). Without this, herdr-app falls back to the macOS default app (Xcode).
import { exec, appHome } from "herdr";

export async function handleLink({ link }) {
  if (!link.path) return "pass"; // remote or unresolved: let Herdr try
  const url = "file://" + encodeURI(link.path).replace(/#/g, "%23") + (link.line ? `:${link.line}` : "");
  const r = await exec("/usr/bin/env", [`HERDR_PLUGIN_CLICKED_URL=${url}`, `${appHome()}/mods/open-in-cursor/open`]);
  return r.code === 0 ? "handled" : "pass";
}
