// Binary contextual sequence tagger. One score per word. No autoregressive pass.
const Cleanup = (() => {
 const repeats = new Set("i we you she he it they my the his our to a an this that and can is want would could will need have am are i'm i'll please".split(" "))
 const hesitation = /^(um+|uh+|erm+|uhm+)$/i
 function tokens(line) {
  const words=Array.from(line.matchAll(/\S+/gu),m=>({raw:m[0],at:m.index,word:m[0].toLowerCase().replace(/^[^a-z0-9]+|[^a-z0-9]+$/g,'')}))
  const at=i=>words[i]?.word??''
  let quote=false
  return words.map(({raw,at:start,word},i)=>{
    const quoted=quote||/["“”‘’\x60]/.test(raw)
    if((raw.match(/["“”\x60]/g)||[]).length%2) quote=!quote
    const f=hesitation.test(word), dup=!!word&&word===at(i+1)
    const two=!!word&&i+3<words.length&&word===at(i+2)&&at(i+1)===at(i+3)&&word!==at(i+1)
    const letters=/^[a-zA-Z]+[a-zA-Z'’]*[,–-]?$/.test(raw)
    const named=/^(word|spell|say|says|mean|typed|called|write|sound|term|remove|type|token|short|acronym|quote|between|letter|the|an|a)$/.test(at(i-1))
    const context=/^(means|is|stood|stands|appears|sound|spelled|twice|again|literally)$/.test(at(i+1))
    const caps=raw.toUpperCase()===raw && word.length>1
    const common=repeats.has(word), stop=/[.!?:;]$/.test(raw)
    const highRisk=/^(not|no|never|cannot|can't|won't|yes|very|so|really|quite|had|that|much|far|too|bye|thank)$/.test(word)
    const features=[1,+f,+dup,+(dup&&common),+(two&&common),+quoted,+caps,+(f&&named),+(f&&context),+stop,
      +(!letters),+highRisk,+(!at(i+1)),+(i===0&&f),+(/,$/.test(raw)&&f),+(dup&&/,$/.test(raw)),
      +(f&&/^(uh|huh|oh)$/.test(at(i+1))),+(dup&&at(i-1)===word)]
    // Whitelist structural edits. No free generation or semantic substitutions.
    const candidate=(f||((dup||two)&&common))&&letters&&!highRisk&&!caps&&!quoted&&!stop
    return {raw,word,start,features,candidate,f,dup,two}
  })
 }
 function predict(w,x){let s=0;for(let j=0;j<w.length;j++) s+=w[j]*x[j];return 1/(1+Math.exp(-s))}
 function edit(line,model,cutoff=model.threshold){
   if(line.includes('\n')||line.length>3000)return line
   const pieces=tokens(line)
   const deleted=new Set()
   for(let i=0;i<pieces.length;i++){
    const x=pieces[i]
    if(!x.candidate||predict(model.weights,x.features)<cutoff) continue
    // An optional second pass may veto a deletion, never introduce one.
    if(x.f && model.pauseGuard && model.pauseGuard(pieces,i)) continue
    if(x.two&&!x.dup&&!x.f){
      const next=pieces[i+1]
      if(!/^[A-Za-z']+$/.test(next.raw)||/^(not|never|no)$/.test(next.word))continue
      // A restart can otherwise remove a protected filler as its second token.
      if(next.f && model.pauseGuard && model.pauseGuard(pieces,i+1))continue
      deleted.add(i+1)
    }
    deleted.add(i)
   }
   if(!deleted.size||deleted.size===pieces.length)return line
   let result=line
   for(const i of [...deleted].sort((a,b)=>b-a)){
     const x=pieces[i]
     result=result.slice(0,x.start)+result.slice(x.start+x.raw.length).replace(/^[ \t]+/,'')
   }
   return result.trim()||line
 }
 return {tokens,predict,edit}
})()
