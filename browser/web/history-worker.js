// Parse locally in a disposable worker. Passwords and keys never enter the
// transport worker or a persistent browser store.
import { compileStreaming } from "./protocol/history.mjs";
self.onmessage = async ({data:{bytes,password,owner,peer}}) => {
  try {
    const module = await compileStreaming(fetch("./protocol/history.wasm"));
    (await module.instantiate({})).invokeMain();
    postMessage(await self.xveilHistory(bytes,password,owner,peer));
  } catch {
    postMessage("");
  } finally {
    bytes.fill(0);
    self.close();
  }
};
