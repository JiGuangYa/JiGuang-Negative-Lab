import {t} from '../i18n'
import {defaults,recipe,frame,stocks,standard} from '../bridge/generated/spec'
import type {StudioState,FilmRoll,FilmAsset,FilmAdjustments,FilmStripFrame,FilmStripTemplate,NormalizedPoint,HealSpot,ImageMetadata,FilmAnalysis,ColorLook} from '../bridge/generated/studio'
export const id=()=>crypto.randomUUID()
export const now=()=>Date.now()/1000-978307200
export const rgb=(red:number,green:number,blue:number)=>({red,green,blue})
export function analysis():FilmAnalysis{
 return {version:1,aperture:frame,low:rgb(.018,.01,.008),high:rgb(.77,.48,.23),channelGamma:rgb(1,1,1),filmBase:rgb(.89,.57,.31),confidence:.96,apertureSampleCount:16840,filmBaseSampleCount:1276,analyzedAt:now()}
}
export const scene=(filename:string)=>Number(filename.match(/\d+(?=\.)/)?.[0]??1)%12
export function makeRoll(name:string,index:number,count:number,paths?:string[]):FilmRoll{
 const sourceFolder='file:///D:/Scans/'+name+'/'
 const assets=Array.from({length:count},(_,i):FilmAsset=>{
  const filename=paths?.[i]?.split(/[\\/]/).pop()||['KAM','ALP','SIL','LAB'][index]+'_'+String(i+1).padStart(3,'0')+'.tif'
  const isConverted=!paths&&i%6!==4&&i%12!==6
  const wide=scene(filename)===7
  return {id:id(),url:paths?.[i]||sourceFolder+filename,filename,importedAt:816000000-index*86400+i,capturedAt:815903040-index*86400+i*61,isFavorite:!paths&&i%6===0,rating:paths?0:[4,3,0,5,0,2][i%6],colorLabel:paths?0:[1,0,0,5,0,4][i%6],isEdited:isConverted,isConverted,adjustments:defaults,filmAnalysis:isConverted?analysis():undefined,originalFileInfo:{width:wide?10800:5400,height:wide?1500:3600}}
 })
 return {id:id(),name,sourceFolder,assets,createdAt:now(),filmStock:stocks[[2,7,8,0][index]],rawOrientationPolicy:'camera'}
}
export function metadata(assets:FilmAsset[]):Record<string,ImageMetadata>{
 return Object.fromEntries(assets.map(a=>[a.id,{pixelWidth:a.originalFileInfo!.width,pixelHeight:a.originalFileInfo!.height,camera:'Nikon Z 7II',lens:'NIKKOR Z MC 105mm f/2.8 VR S',focalLengthMM:105,apertureFNumber:8,isoSpeed:64,exposureTimeSeconds:1/80,mayHaveInfraredChannel:scene(a.filename)===2}]))
}
export function equalFrames(count:number,vertical=false,start=.012,end=.012,cross=.08,gap=.012):FilmStripFrame[]{
 const size=(1-start-end-gap*(count-1))/count
 return Array.from({length:count},(_,i)=>{
  const pos=start+(size+gap)*i
  return {index:i+1,confidence:.94,crop:vertical?{x:cross,y:1-pos-size,width:1-2*cross,height:size}:{x:pos,y:cross,width:size,height:1-2*cross}}
 })
}
export function look(name:string):ColorLook{return {id:id(),name,sourceFilename:name+'.cube',importedAt:now(),cube:{title:name,size:33}}}
export function makeLibrary(q:URLSearchParams):StudioState{
 const rolls=q.has('empty')?[]:[makeRoll(t('coast'),0,q.has('large')?5000:18),makeRoll(t('alps'),1,12),makeRoll(t('silver'),2,10),makeRoll(t('lab'),3,8)]
 const first=rolls[0]?.assets[0]
 const assets=rolls.flatMap(r=>r.assets)
 const developmentPresets=[[.25,.08,-.2,.15,.08,-.06,200,5,0,.88],[.15,.04,-.12,.08,.04,-.03,0,0,.04,.94],[.3,-.02,-.28,.22,.03,-.02,280,8,-.04,.90],[.2,.18,-.12,.05,.12,-.15,80,2,.06,.84],[0,0,0,0,0,0,0,0,0,1]].map(([exposure,contrast,highlights,shadows,whites,blacks,temperature,tint,saturation,gamma],i)=>({
  id:'9A00000'+(i+1)+'-4A4E-4C42-9000-00000000000'+(i+1),version:1,name:t('preset'+i),summary:t('summary'+i),createdAt:now(),updatedAt:now(),isBuiltIn:true,adjustments:{...defaults,exposure,contrast,highlights,shadows,whites,blacks,temperature,tint,saturation,gamma}
 }))
 const filmStripTemplates=[6,4,3].map((n):FilmStripTemplate=>({id:id(),version:1,name:(n===3?'120':'35 mm')+' · '+n,summary:'',axis:'horizontal',frames:equalFrames(n),isBuiltIn:true,createdAt:now(),updatedAt:now()}))
 if(first&&q.has('missingLUT'))first.adjustments={...defaults,colorLookID:id()}
 return {rolls,metadata:metadata(assets),missingOriginals:assets.length?[assets[8].id,assets.at(-1)!.id]:[],degraded:assets.length?{[assets[9].id]:t('heal.brush')}:{},selectedAssetID:first?.id,selectedAssetIDs:first?[first.id]:[],selectedRollID:rolls[0]?.id,selectedSection:'roll',searchText:'',sortOrder:'filenameAscending',libraryFilter:{minimumRating:0,favoritesOnly:false,developmentState:'any'},filteredAssets:[],counts:{},preferences:{appearance:q.get('theme')==='light'?'light':'dark',autoAdvance:false,previewQuality:'standard',showsFilmstrip:q.has('strip'),showHistogram:true},developmentPresets,filmStripTemplates,colorLooks:[look('Tungsten 80A'),look('Summer Print'),look('Bleach Bypass')],canUndo:false,canRedo:false,exportRecipe:recipe,exportDestinationFolder:'D:/JNL Exports',exportJobs:[],queuePaused:q.has('paused'),libraryFolderURL:'D:/JNL/Library',backupDate:818400000,protection:q.has('locked')?'locked':q.has('damaged')?'damaged':q.has('unsaved')?'saveFailed':undefined,backupWarning:q.has('warning'),update:q.has('update')?'ready':'idle',version:'0.24.0',availableVersion:'0.25.0'}
}
export function spot(points:NormalizedPoint[],radius:number,mode:HealSpot['mode']):HealSpot{
 const {x,y}=points[0]
 return {id:id(),points,radius,mode,source:{x:x+(x>.5?-1:1)*Math.max(.055,radius*2.2),y},isSourceManual:false,feather:.35,opacity:1,origin:'manual',isEnabled:true}
}
export function paste(target:FilmAdjustments,source:FilmAdjustments,groups=standard):FilmAdjustments{
 const fields:Record<string,(keyof FilmAdjustments)[]>={conversion:['negativeConversionMethod','densityCalibration','gamma','saturation'],tone:['exposure','contrast','highlights','shadows','whites','blacks','toneModel'],white:['temperature','tint'],grade:['colorGrading'],lut:['colorLookID'],skin:['skinProtection'],border:['preserveSprockets','borderTone'],masks:['localAdjustments'],orientation:['rotationQuarterTurns','isHorizontallyFlipped','straightenDegrees','keystoneHorizontal','keystoneVertical'],crop:['crop'],heal:['healSpots']}
 const next={...target}
 for(const group of groups)for(const k of fields[group])Object.assign(next,{[k]:structuredClone(source[k])})
 if(groups.includes('conversion'))for(const ref of [next.densityCalibration?.filmBase,next.densityCalibration?.maximumDensity])if(ref){delete ref.point;delete ref.sourceAssetID}
 return next
}
export function browse(s:StudioState){
 const counts:Record<string,number>={};const visible:FilmAsset[]=[]
 const missing=new Set(s.missingOriginals),filter=s.libraryFilter,text=s.searchText.trim().toLowerCase()
 for(const r of s.rolls)for(const a of r.assets){
  const entries=a.trashedAt?['trash']:[r.id,'allPhotos',...(r===s.rolls[0]?['recentImports']:[]),...(a.isEdited?['recentlyEdited']:[]),...(a.isFavorite?['favorites']:[]),...(!a.isConverted?['unconverted']:[]),...(missing.has(a.id)?['missingOriginals']:[])]
  for(const key of entries)counts[key]=(counts[key]||0)+1
  if(!entries.includes(s.selectedSection==='roll'?s.selectedRollID!:s.selectedSection))continue
  if(a.rating<filter.minimumRating||filter.favoritesOnly&&!a.isFavorite||filter.colorLabel!==undefined&&filter.colorLabel!==a.colorLabel||filter.developmentState!=='any'&&(filter.developmentState==='converted')!==a.isConverted)continue
  if(text&&![a.filename,r.name,r.filmStock].some(n=>n.toLowerCase().includes(text)))continue
  visible.push(a)
 }
 visible.sort((a,b)=>{
  switch(s.sortOrder){
   case 'filenameAscending':return a.filename.localeCompare(b.filename)
   case 'filenameDescending':return b.filename.localeCompare(a.filename)
   case 'importNewest':return b.importedAt-a.importedAt
   case 'importOldest':return a.importedAt-b.importedAt
   case 'ratingDescending':return b.rating-a.rating
   case 'colorLabel':return a.colorLabel-b.colorLabel
  }
 })
 const ids=visible.map(a=>a.id)
 const set=new Set(ids)
 const selected=s.selectedAssetIDs.filter(i=>set.has(i))
 return {...s,filteredAssets:ids,counts,selectedAssetIDs:selected,selectedAssetID:selected.includes(s.selectedAssetID!)?s.selectedAssetID:selected[0]}
}
export function filename(a:FilmAsset,r:FilmRoll,seq:number,recipe:StudioState['exportRecipe']){
 const fields:Record<string,string>={name:a.filename.replace(/\.[^.]+$/,''),roll:r.name,stock:r.filmStock,seq:String(seq).padStart(3,'0'),rating:String(a.rating),date:new Date(((a.capturedAt??a.importedAt)+978307200)*1000).toISOString().slice(0,10)}
 return ((recipe.filenameTemplate||'{name}').replace(/\{(\w+)\}/g,(_,k)=>fields[k]??'')+recipe.filenameSuffix).replace(/[\\/:*?"<>|]/g,'_')+'.'+(recipe.format==='jpeg'?'jpg':'tif')
}
