// Run with node --test scripts/tests/playing-tab.test.mjs
import assert from "node:assert/strict"
import { createHash } from "node:crypto"
import { readFileSync } from "node:fs"
import { test } from "node:test"
import { runInNewContext } from "node:vm"

const source = path => readFileSync(new URL("../../Keep3/" + path, import.meta.url), "utf8")
const manifest = JSON.parse(source("Resources/PlayingTab/manifest.json"))
const worker = source("Resources/PlayingTab/worker.js")
const tick = () => new Promise(resolve => setImmediate(resolve))
const candidate = {id:5, windowId:9, audible:true, incognito:false}
const makeSignal = () => ({action:"revealAudible",time:Date.now()})

async function fixture(list) {
  const calls = []
  const state = {list, calls, confirmed:candidate}
  const event = () => ({addListener: fn => void 0})
  const channel = {
    onMessage:{addListener(fn){state.message=fn}},
    onDisconnect:event(),
    disconnect(){calls.push("closed")}
  }
  const chrome={
    runtime:{
      connectNative(name){ assert.equal(name, "dev.keep3.playing_tab"); calls.push("connected"); return channel },
      onStartup:event(),onInstalled:event()
    },
    action:{onClicked:event()},
    tabs:{
      query:async q=>{assert.equal(q.audible,true);assert.equal(q.windowType,"normal");return state.list},
      get:async id=>state.confirmed,
      update:async (id, details)=>calls.push("tab:"+id+":"+details.active),
      onUpdated:{addListener(fn){state.changed=fn}}, onRemoved:event()
    },
    windows:{update:async (id,details)=>calls.push("window:"+id+":"+details.focused)}
  }
  runInNewContext(worker,{chrome},{timeout:1000})
  await tick()
  return state
}

test("companion ID and least-privilege manifest",()=>{
  const bytes=Buffer.from(manifest.key,"base64")
  const id=createHash("sha256").update(bytes).digest("hex").slice(0,32)
    .split("").map(n=>String.fromCharCode(97+parseInt(n,16))).join("")
  assert.ok(source("Media/PlayingTabBridge.swift").includes("chrome-extension://"+id+"/"))
  assert.deepEqual(manifest.permissions,["nativeMessaging"])
  assert.equal(manifest.incognito,"not_allowed")
  assert.equal(manifest.content_scripts,undefined)
  assert.equal(manifest.host_permissions,undefined)
})
test("only one audible regular tab is eligible",async()=>{
  for(const list of [[],[candidate,{...candidate,id:88}],[{...candidate,mutedInfo:{muted:true}}],
                     [{...candidate,incognito:true}],[{...candidate,discarded:true}]]){
    const {calls}=await fixture(list)
    assert.deepEqual(calls,[])
  }
  const f=await fixture([candidate])
  f.message(makeSignal())
  await tick()
  assert.deepEqual(f.calls,["connected","tab:5:true","window:9:true"])
})
test("reject ambiguous, moved and expired actions",async()=>{
  const f=await fixture([candidate])
  f.message({action:"revealAudible",time:1})
  f.message({action:"unrelated",time:Date.now()})
  f.list=[candidate,{...candidate,id:12}]
  f.message(makeSignal())
  await tick()
  f.list=[candidate]
  f.confirmed={...candidate,windowId:33}
  f.message(makeSignal())
  await tick()
  assert.deepEqual(f.calls,["connected"])
  f.list=[]
  f.changed(5,{audible:false})
  await tick()
  assert.deepEqual(f.calls,["connected","closed"])
})
