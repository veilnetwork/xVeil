// One systemd timer tick for a fixed TLS endpoint. Only publish an address
// after two independently authenticated connections to the configured node.
import { renameSync, rmSync, writeFileSync } from "node:fs";
import { isAbsolute } from "node:path";
import { pathToFileURL } from "node:url";
import { isIPv4 } from "node:net";
import { nodeVerifier } from "./tunnel.js";

export async function renewEndpoint(file, ip, pin, verifier = nodeVerifier) {
  if (!file || !isAbsolute(file)) throw Error("Absolute lease path required");
  const temp = file + ".next";
  try {
    if (!isIPv4(ip)) throw Error("Expected an IPv4 address");
    const address = "wss://" + ip + "/ws";
    const verify = await verifier(pin);
    if (!await verify(address) || !await verify(address))
      throw Error("Direct WSS verification failed");
    rmSync(temp, {force:true});
    writeFileSync(temp, address, {flag:"wx",mode:0o644});
    renameSync(temp,file);
  } catch (error) {
    rmSync(file, {force:true});
    throw error;
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  await renewEndpoint(process.env.VEIL_WSS_ENDPOINT_FILE,
    process.env.VEIL_WSS_IP,process.env.VEIL_WSS_NODE_ID);
}
