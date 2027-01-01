// Synthetic Jellyfin/Emby server for native iOS integration tests. No accounts
// or data from the reference application are accessed.
const http = require('node:http');
const fs = require('node:fs');
const path = require('node:path');
const root = path.resolve(__dirname, '../.tmp/fixture');
const events = [];
const userData = new Map();
let control = {delayViews:0,delayItems:0};
let mediaOutage;
const runtime = id => id === control.missingRuntimeFor ? undefined : 600000000;
const source = id => ({Id:`source-${id}`,Name:'H.264 · 720P 测试版本',Container:'mp4',RunTimeTicks:runtime(id),SupportsDirectPlay:true,SupportsDirectStream:true,
  MediaStreams:[{Index:0,Type:'Video',Codec:'h264',Width:1280,Height:720,RealFrameRate:24},{Index:1,Type:'Audio',Codec:'aac',Language:'eng',DisplayTitle:'English · AAC'}]});
const movie = i => ({Id:`movie-${i}`,Name:i===0?'星际漫游':`远方的故事 ${String(i+1).padStart(2,'0')}`,Type:'Movie',ProductionYear:2026-i%8,
  Overview:'这是一段本地生成的合成媒体。用于验证真实 iOS 应用的媒体浏览、玻璃界面、续播、字幕音轨与播放进度；没有使用真实服务器或私人媒体。',
  RunTimeTicks:runtime(`movie-${i}`),CommunityRating:8.8-i%4*.2,Genres:['科幻','冒险'],Tags:['精选'],ImageTags:{Primary:`art-${i%6}`,Thumb:`art-${i%6}`},BackdropImageTags:[`art-${i%6}`],
  UserData:{PlaybackPositionTicks:i===0?50000000:0,Played:false,IsFavorite:false,...userData.get(`movie-${i}`)},
  MediaSources:[source(`movie-${i}`)],People:[{Id:'person-1',Name:'测试导演',Type:'Director',PrimaryImageTag:'art-1'},{Id:'person-2',Name:'测试演员',Role:'旅行者',Type:'Actor',PrimaryImageTag:'art-2'}],
  Chapters:[{Name:'启程',StartPositionTicks:0,ImageTag:'art-0'},{Name:'远方',StartPositionTicks:200000000,ImageTag:'art-2'}]});
const series = {Id:'series-1',Name:'群星之间',Type:'Series',ProductionYear:2025,Overview:'合成剧集，用于验证选季、单集详情与相邻播放。',Genres:['科幻'],ImageTags:{Primary:'art-2'},BackdropImageTags:['art-2']};
const episodes = Array.from({length:8},(_,i)=>({...movie(i),Id:`episode-${i}`,Name:`第 ${i+1} 次启航`,Type:'Episode',SeriesId:series.Id,SeriesName:series.Name,ParentIndexNumber:1,IndexNumber:i+1,MediaSources:[source(`episode-${i}`)]}));
episodes[0].ParentLogoItemId = series.Id;
episodes[0].ParentLogoImageTag = 'orbit-logo';
const movies = () => Array.from({length:74},(_,i)=>movie(i));
const boxes = Array.from({length:8},(_,i)=>({Id:`box-${i}`,Name:`旅行合集 ${i+1}`,Type:'BoxSet',ImageTags:{Primary:`art-${i%6}`}}));
const libraries = [{Id:'lib-movies',Name:'电影',Type:'CollectionFolder',CollectionType:'movies',ImageTags:{Primary:'art-0'}},{Id:'lib-series',Name:'剧集',Type:'CollectionFolder',CollectionType:'tvshows',ImageTags:{Primary:'art-2'}},{Id:'lib-boxes',Name:'合集',Type:'CollectionFolder',CollectionType:'boxsets',ImageTags:{Primary:'art-3'}}];
libraries.push({Id:'lib-fallback',Name:'无封面媒体库',Type:'CollectionFolder',CollectionType:'movies'});
const allItems = () => [...movies(),series,...episodes,...boxes,...libraries];
const server = http.createServer(async(req,res)=>{
  const url = new URL(req.url,'http://fixture');
  const route = url.pathname.replace(/^\/proxy(?:\/emby)?/, '').replace(/^\/emby/, '');
  const json = (value,status=200)=>{res.writeHead(status,{'Content-Type':'application/json'});res.end(JSON.stringify(value));};
  const page = items=>{const offset=Number(url.searchParams.get('StartIndex')||0),limit=Number(url.searchParams.get('Limit')||items.length);return {Items:items.slice(offset,offset+limit),TotalRecordCount:items.length,StartIndex:offset};};
  const playbackFixture = route.match(/^\/fixture\/(tvos(?:-uhd)?|truehd|pgs|hls|dv)\/([^/]+)$/);
  if (playbackFixture) {
    const [, folder, name] = playbackFixture;
    if (folder === 'dv') {
      if (!/^(02-DV81-Steady|03-DV81-Step4s|04-DV7-MEL-Step4s|06-DV7-MEL-L2-Step4s-TrueHD-Subs)\.mkv$/.test(name)) return json({}, 404);
    } else if (!/^(sample\.mkv|dolby(?:-edit)?\.mkv|master\.m3u8|video\.m3u8|init\.mp4|seg[0-9]+\.(?:m4s|ts)|control\.m3u8|avc-init\.mp4|avc[0-9]+\.m4s)$/.test(name)) return json({}, 404);
    const file = path.join(root, folder, name);
    if (!fs.existsSync(file)) return json({}, 404);
    const size = fs.statSync(file).size;
    const range = req.headers.range?.match(/^bytes=(\d+)-(\d*)$/);
    const start = range ? Number(range[1]) : 0;
    const end = range?.[2] ? Math.min(Number(range[2]), size - 1) : size - 1;
    if (start > end) { res.writeHead(416, {'Content-Range': `bytes */${size}`}); return res.end(); }
    res.writeHead(range ? 206 : 200, {
      'Content-Type': name.endsWith('.m3u8') ? 'application/vnd.apple.mpegurl' : name.endsWith('.mkv') ? 'video/x-matroska' : name.endsWith('.ts') ? 'video/mp2t' : 'video/mp4',
      'Content-Length': end - start + 1,
      'Accept-Ranges': 'bytes',
      ...(range ? {'Content-Range': `bytes ${start}-${end}/${size}`} : {}),
    });
    if (req.method === 'HEAD') return res.end();
    return fs.createReadStream(file, {start, end}).pipe(res);
  }
  if (route.startsWith('/fixture/screenshot/')) {const name=route.split('/').pop(); if(!/^[a-zA-Z0-9-]+$/.test(name))return json({},400);const chunks=[];for await(const chunk of req)chunks.push(chunk);const out=path.resolve(__dirname,'../docs/verification');fs.mkdirSync(out,{recursive:true});fs.writeFileSync(path.join(out,name+'.png'),Buffer.concat(chunks));return json({ok:true});}
  if (route === '/fixture/events') return json(events);
  if (route === '/fixture/reset') { events.length=0;userData.clear();control={delayViews:0,delayItems:0};return json({ok:true}); }
  if (route === '/fixture/control') {let raw='';for await(const chunk of req)raw+=chunk;control={...control,...JSON.parse(raw||'{}')};return json({ok:true});}
  if (route === '/Items/series-1/Images/Logo') {
    const file = path.join(root, 'orbit-logo.png');
    if (!fs.existsSync(file)) return json({}, 404);
    res.writeHead(200, {'Content-Type': 'image/png'});
    return fs.createReadStream(file).pipe(res);
  }
  if (route.includes('/Images/')) {const tag=url.searchParams.get('tag')||'art-0';const file=path.join(root,`${/^art-[0-5]$/.test(tag)?tag:'art-0'}.jpg`);res.writeHead(200,{'Content-Type':'image/jpeg'});return fs.createReadStream(file).pipe(res);}
  if (route.startsWith('/Videos/') && !route.endsWith('ActiveEncodings')) {
    const embedded = route === '/Videos/subtitle-test/stream';
    const file=path.join(root,embedded ? 'embedded-subtitle.mkv' : route === '/Videos/sync-audio/stream' ? 'sync-audio.mp4' : 'sample.mp4');const size=fs.statSync(file).size;const match=req.headers.range?.match(/^bytes=(\d+)-(\d*)$/);const start=match?Number(match[1]):0,end=match&&match[2]?Math.min(Number(match[2]),size-1):size-1;
    events.push({kind:'media',range:!!match});res.writeHead(match?206:200,{'Content-Type':embedded ? 'video/x-matroska' : 'video/mp4','Accept-Ranges':'bytes','Content-Length':end-start+1,...(match?{'Content-Range':`bytes ${start}-${end}/${size}`}:{})});
    // Exhaust the initial buffer. All Range retries are subject to the same
    // outage and resume at the same deadline as the original connection.
    const boundary = Math.floor(size / 16);
    const stall = Math.min(10000, Math.max(0, Number(control.stallMediaMs)));
    if (stall && req.method === 'GET' && end >= boundary) {
      const state = control;
      const resume = (from) => {
        if (mediaOutage?.state !== state || mediaOutage.route !== route) {
          mediaOutage = {state, route, until: Date.now() + stall};
        }
        setTimeout(() => {
          if (!res.destroyed) fs.createReadStream(file, {start: from, end}).pipe(res);
        }, Math.max(0, mediaOutage.until - Date.now()));
      };
      if (start >= boundary) return resume(start);
      const first = fs.createReadStream(file, {start, end: boundary - 1});
      first.once('end', () => resume(boundary));
      return first.pipe(res, {end: false});
    }
    return fs.createReadStream(file,{start,end}).pipe(res);
  }
  let body='';for await(const chunk of req)body+=chunk;
  const data=body?JSON.parse(body):{};
  events.push({kind:'api',method:req.method,path:route,rawPath:url.pathname,params:Object.fromEntries([...url.searchParams].filter(([k])=>k!=='api_key')),position:data.PositionTicks,itemId:data.ItemId,playSessionId:data.PlaySessionId,auth:req.headers['x-emby-authorization']?.startsWith('MediaBrowser '),standardAuth:!!req.headers.authorization,ua:req.headers['user-agent']});
  res.on('close',()=>{if(!res.writableEnded)events.push({kind:'cancelled',path:route,params:Object.fromEntries([...url.searchParams].filter(([k])=>k!=='api_key'))});});
  const delay = route==='/Users/fixture-user/Views'?control.delayViews:route==='/Users/fixture-user/Items'?control.delayItems:route.endsWith('/PlaybackInfo')?control.delayPlaybackInfo:0;
  if(delay){await new Promise(resolve=>setTimeout(resolve,Math.min(10000,Math.max(0,Number(delay)))));if(res.destroyed)return;}
  if(route==='/System/Info/Public')return json({Id:'synthetic-server',Version:'10.11.0',ProductName:'Jellyfin Server',ServerName:'本地合成影院'});
  if(route==='/Users/AuthenticateByName')return json({AccessToken:'synthetic-token',ServerId:'synthetic-server',User:{Id:'fixture-user',Name:data.Username||'fixture'}});
  if(route==='/Users/fixture-user/Views')return json(page(libraries));
  if(route.endsWith('/Items/Resume'))return json(page([movie(0)]));
  if(route==='/Shows/NextUp')return json(page([episodes[0]]));
  if(route==='/Shows/series-1/Seasons')return json({Items:[{Id:'season-1',Name:'第 1 季',Type:'Season'}],TotalRecordCount:1});
  if(route==='/Shows/series-1/Episodes')return json(page(episodes));
  if(route.endsWith('/Similar'))return json(page(movies().slice(2)));
  if(route.endsWith('/PlaybackInfo')) {const id=route.split('/')[2];return json({PlaySessionId:`session-${id}`,MediaSources:[source(id)]});}
  if(route==='/Items/Filters')return json({Genres:['科幻','冒险'],Tags:['精选','合成'],Years:[2026,2025,2024]});
  if(['/Genres','/Tags','/Years'].includes(route))return json(page((route==='/Genres'?['科幻','冒险']:route==='/Tags'?['精选','合成']:['2026','2025']).map(Name=>({Name}))));
  if(route.startsWith('/api/danmu/')) {res.writeHead(200,{'Content-Type':'application/xml'});return res.end('<i>'+Array.from({length:45},(_,i)=>`<d p="${i+1},${i%6===0?5:1},24,16777215">合成弹幕 ${i+1} · 真实媒体时钟同步</d>`).join('')+'</i>');}
  if(route.startsWith('/Sessions/')){res.writeHead(204);return res.end();}
  if(route.includes('/FavoriteItems/')||route.includes('/PlayedItems/')) {const id=route.split('/').pop();userData.set(id,{...userData.get(id),[route.includes('/FavoriteItems/')?'IsFavorite':'Played']:req.method==='POST'});res.writeHead(204);return res.end();}
  if(route.startsWith('/Users/fixture-user/Items/'))return json(allItems().find(i=>i.Id===route.split('/').pop())||movie(0));
  if(route==='/Users/fixture-user/Items') {
    const parent=url.searchParams.get('ParentId'),types=url.searchParams.get('IncludeItemTypes');
    let items=parent==='lib-series'?[series]:parent==='lib-boxes'||types==='BoxSet'?boxes:movies();
    if (url.searchParams.has('SearchTerm')) {const allowed=types?new Set(types.split(',')):null;items=allItems().filter(i=>i.Name.includes(url.searchParams.get('SearchTerm'))&&(!allowed||allowed.has(i.Type)));}
    if(url.searchParams.get('Filters')==='IsFavorite')items=items.filter(i=>i.UserData?.IsFavorite);
    if(url.searchParams.get('Filters')==='IsPlayed')items=[{...movie(1),UserData:{Played:true}}];
    if(url.searchParams.has('Genres'))items=items.filter(i=>i.Genres?.includes(url.searchParams.get('Genres').split('|')[0]));
    if(url.searchParams.has('Tags'))items=items.filter(i=>url.searchParams.get('Tags').split('|').some(tag=>i.Tags?.includes(tag)));
    if(url.searchParams.has('Years'))items=items.filter(i=>url.searchParams.get('Years').split(',').includes(String(i.ProductionYear)));
    if(url.searchParams.get('SortOrder')==='Descending')items.reverse();
    return json(page(items));
  }
  return json({Items:[],TotalRecordCount:0});
});
const port = Number(process.env.JELLUME_FIXTURE_PORT || 5277);
server.listen(port, '127.0.0.1', () => console.log(`Synthetic fixture listening on 127.0.0.1:${port}`));
