import fs from 'node:fs/promises';
import path from 'node:path';
const allowed=/\.(html|css|js|mjs|json|svg|png|jpe?g|webp|gif|ico|woff2?|ttf|webmanifest|mp4|mp3|wav|ogg|txt)$/i;
const forbidden=/^(?:deploy-pages\.mjs|.*(?:test|secret|credential|password|\.pem|\.key)(?:\.|$)|package(?:-lock)?\.json)$/i;
const secret=/(?:-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----|\bsk_(?:live|test)_[A-Za-z0-9]{16,}\b|\bpostgres(?:ql)?:\/\/[^\s/@:]+:[^\s/@]+@|\b(?:ghp_|github_pat_|sk-proj-)[A-Za-z0-9_-]{20,})/;
const out='dist-public';await fs.mkdir(out,{recursive:true});
async function copy(source,relative=''){
 for(const file of await fs.readdir(source,{withFileTypes:true})){
 if(file.isSymbolicLink()||file.name.startsWith('.'))continue;
 const rel=path.join(relative,file.name),src=path.join(source,file.name),dest=path.join(out,rel);
 if(file.isDirectory()){if(!relative&&file.name==='vendor')await copy(src,rel);continue;}
 if(!file.isFile()||!allowed.test(file.name)||forbidden.test(file.name))continue;
 if(/\.(html|js|mjs|json|txt|css)$/i.test(file.name)&&secret.test(await fs.readFile(src,'utf8')))throw Error('Potential credential: '+rel);
 await fs.mkdir(path.dirname(dest),{recursive:true});await fs.copyFile(src,dest);
 }
}
await copy('.');await fs.access(path.join(out,'index.html'));await fs.access(path.join(out,'admin.html'));console.log('Safe public build ready.');
