import type {FilmStripFrame,NormalizedPoint,HealSpot,FilmAsset,FilmRoll,StudioState} from './studio'
export function equalFrames(count:number,vertical=false,start=.012,end=.012,cross=.08,gap=.012):FilmStripFrame[]{
 const size=(1-start-end-gap*(count-1))/count
 return Array.from({length:count},(_,i)=>{
  const pos=start+(size+gap)*i
  return {index:i+1,confidence:.94,crop:vertical?{x:cross,y:1-pos-size,width:1-2*cross,height:size}:{x:pos,y:cross,width:size,height:1-2*cross}}
 })
}
export function spot(points:NormalizedPoint[],radius:number,mode:HealSpot['mode']):HealSpot{
 const {x,y}=points[0]
 return {id:crypto.randomUUID(),points,radius,mode,source:{x:x+(x>.5?-1:1)*Math.max(.055,radius*2.2),y},isSourceManual:false,feather:.35,opacity:1,origin:'manual',isEnabled:true}
}
export function filename(a:FilmAsset,r:FilmRoll,seq:number,recipe:StudioState['exportRecipe']){
 const fields:Record<string,string>={name:a.filename.replace(/\.[^.]+$/,''),roll:r.name,stock:r.filmStock,seq:String(seq).padStart(3,'0'),rating:String(a.rating),date:new Date(((a.capturedAt??a.importedAt)+978307200)*1000).toISOString().slice(0,10)}
 return ((recipe.filenameTemplate||'{name}').replace(/\{(\w+)\}/g,(_,k)=>fields[k]??'')+recipe.filenameSuffix).replace(/[\\/:*?"<>|]/g,'_')+'.'+(recipe.format==='jpeg'?'jpg':'tif')
}
