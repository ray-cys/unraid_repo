<?php
// Read-only, bounded native API collector. Credentials never leave this process.
// Config paths are resolved from current Docker mounts, never guessed host paths.
function mpText($v,$max=500){
    return is_scalar($v)?mbSafe(preg_replace('/[\x00-\x1f]+/',' ',(string)$v),$max):'';
}
function mbSafe($v,$n){
    return function_exists('mb_strcut')?mb_strcut($v,0,$n,'UTF-8'):substr($v,0,$n);
}
function mpEpoch($v){
    if(is_numeric($v))return (int)$v;
    $t=is_string($v)?strtotime($v):false;
    return $t===false?0:$t;
}
function mpExec($args){
    $pipes=[];
    $p=proc_open(array_merge(['timeout','--kill-after=2','10'],$args),[0=>['pipe','r'],1=>['pipe','w'],2=>['file','/dev/null','a']],$pipes);
    if(!is_resource($p))throw new Exception('Docker inventory unavailable');
    fclose($pipes[0]);
    $v=stream_get_contents($pipes[1],16777217);
    fclose($pipes[1]);
    $rc=proc_close($p);
    if($rc||strlen($v)>16777216)throw new Exception('Docker inventory incomplete');
    return $v;
}
function mpConfig($c,$native){
    $best=null;
    $len=-1;
    foreach($c['Mounts']??[] as $m){
        $d=rtrim($m['Destination'],'/');
        if(($native===$d||str_starts_with($native,$d.'/'))&&strlen($d)>$len){
            $best=$m;
            $len=strlen($d);
        }
    }
    if(!$best||$best['Type']!=='bind')throw new Exception('Native configuration bind unavailable');
    $p=rtrim($best['Source'],'/').substr($native,$len);
    if(is_link($p)||!is_file($p)||!is_readable($p)||filesize($p)>8388608)throw new Exception('Native configuration unavailable');
    return file_get_contents($p);
}
function mpConnection($c,$port,$base='',$ssl=false,$headers=[],$query=[]){
    if(!is_numeric($port)||$port<1||$port>65535||($base!==''&&!preg_match('#^/[A-Za-z0-9/_-]*$#',$base)))throw new Exception('Native API route invalid');
    $routes=[];
    $bind=$c['NetworkSettings']['Ports'][$port.'/tcp']??[];
    foreach($bind as $b){
        $host=$b['HostIp'];
        if(in_array($host,['0.0.0.0','::','']))$host='127.0.0.1';
        if(filter_var($host,FILTER_VALIDATE_IP,FILTER_FLAG_IPV4))$routes[]=$host.':'.$b['HostPort'];
    }
    if(($c['HostConfig']['NetworkMode']??'')==='host')$routes[]='127.0.0.1:'.$port;
    foreach($c['NetworkSettings']['Networks']??[] as $n){
        $ip=$n['IPAddress']??'';
        if(filter_var($ip,FILTER_VALIDATE_IP,FILTER_FLAG_IPV4))$routes[]=$ip.':'.$port;
    }
    if(!$routes)throw new Exception('No verified native API route');
    return ['routes'=>array_values(array_unique($routes)),'base'=>rtrim($base,'/'),'ssl'=>$ssl,'headers'=>$headers,'query'=>$query];
}
function mpGet($conn,$path,$query=[],$xml=false){
    global $mpCalls,$mpStarted;
    $mpCalls++;
    if($mpCalls>90||microtime(true)-$mpStarted>85)throw new Exception('Bounded API budget reached');
    $error='Native API unavailable';
    foreach(array_slice($conn['routes'],0,2) as $route){
        $url=($conn['ssl']?'https':'http').'://'.$route.$conn['base'].$path;
        $q=array_merge($conn['query'],$query);
        if($q)$url.='?'.http_build_query($q);
        $ch=curl_init($url);
        $body='';
        $overflow=false;
        curl_setopt_array($ch,[CURLOPT_HTTPGET=>true,CURLOPT_RETURNTRANSFER=>false,CURLOPT_PROXY=>'',CURLOPT_CONNECTTIMEOUT=>2,CURLOPT_TIMEOUT=>5,CURLOPT_FOLLOWLOCATION=>false,CURLOPT_HTTPHEADER=>$conn['headers'],CURLOPT_WRITEFUNCTION=>function($ch,$chunk)use(&$body,&$overflow){
            if(strlen($body)+strlen($chunk)>16777216){
                $overflow=true;return 0;
            }
            $body.=$chunk;return strlen($chunk);
        }
        ]);
        $ok=curl_exec($ch);
        $status=curl_getinfo($ch,CURLINFO_RESPONSE_CODE);
        curl_close($ch);
        if(!$ok||$status!==200){
            $error=$overflow?'Native response exceeds limit':($status?'Native API HTTP '.$status:'Native API transport unavailable');
            continue;
        }
        if($xml){
            $v=@simplexml_load_string($body,'SimpleXMLElement',LIBXML_NONET);
            if(!$v)throw new Exception('Native XML invalid');
            return $v;
        }
        $v=json_decode($body,true,512,JSON_THROW_ON_ERROR);
        if(!is_array($v))throw new Exception('Native response schema invalid');
        return $v;
    }
    throw new Exception($error);
}
function mpIni($raw){
    $out=[];
    $section='';
    $sub=false;
    foreach(explode("\n",$raw) as $line){
        $line=trim($line);
        if(preg_match('/^\[\[/', $line)){
            $sub=true;
            continue;
        }
        if(preg_match('/^\[([^\]]+)\]$/',$line,$m)){
            $section=$m[1];
            $sub=false;
            continue;
        }
        if(!$sub&&$section!==''&&preg_match('/^([A-Za-z0-9_]+)\s*=\s*(.*)$/',$line,$m))$out[$section][$m[1]]=trim($m[2]," \t\r\"'");
    }
    return $out;
}
function mpSubtitleEpoch($value,$c){
    $zone='';
    foreach($c['Config']['Env']??[] as $e)if(str_starts_with($e,'TZ='))$zone=substr($e,3);
    if(!$zone||!is_string($value)||!preg_match('#^\d{2}/\d{2}/\d{2} \d{2}:\d{2}:\d{2}$#',$value))return 0;
    try{
        $d=DateTimeImmutable::createFromFormat('!m/d/y H:i:s',$value,new DateTimeZone($zone));
        return $d?$d->getTimestamp():0;
    }
    catch(Throwable $e){
        return 0;
    }
}
function mpFields($r,$fields){
    $v=[];
    foreach($fields as $k)$v[$k]=$r[$k]??null;
    return $v;
}
function mpPages($conn,$path,$kind,$extra=[],$cutoff=0){
    $rows=[];
    $complete=false;
    $total=null;
    for($i=0;$i<($kind==='seerr'?10:4);$i++){
        $q=$kind==='seerr'?['take'=>100,'skip'=>$i*100,'sort'=>'modified']:['start'=>$i*250,'length'=>250];
        $p=mpGet($conn,$path,array_merge($q,$extra));
        $part=$p[$kind==='seerr'?'results':'data']??null;
        if(!is_array($part)||!array_is_list($part))throw new Exception('Native page schema invalid');
        $total=$kind==='seerr'?($p['pageInfo']['results']??null):($p['total']??null);
        $rows=array_merge($rows,$part);
        if($cutoff&&$part&&mpEpoch(end($part)['updatedAt']??'')<$cutoff){
            $complete=true;
            break;
        }
        if(count($part)<($kind==='seerr'?100:250)||(is_numeric($total)&&count($rows)>=$total)){
            $complete=true;
            break;
        }
    }
    return ['rows'=>$rows,'complete'=>$complete,'total'=>$total];
}
function mpArr($c){
    $x=@simplexml_load_string(mpConfig($c,'/config/config.xml'),'SimpleXMLElement',LIBXML_NONET);
    if(!$x||(string)$x->ApiKey==='')throw new Exception('Arr native configuration invalid');
    $ssl=strtolower((string)$x->EnableSsl)==='true';
    $a=mpConnection($c,(int)($ssl?$x->SslPort:$x->Port),(string)$x->UrlBase,$ssl,['X-Api-Key: '.(string)$x->ApiKey]);
    $info=mpGet($a,'/api');
    $version=$info['current']??null;
    if(!in_array($version,['v3','v5'],true))throw new Exception('Arr API contract unsupported');
    $a['base'].='/api/'.$version;
    return $a;
}
function mpArrHistory($a,$kind,$cutoff,$fetch=null){
    global $mpCalls,$mpStarted;
    $fetch ??= 'mpGet';
    $pageSize=1000;$pageLimit=12;$pages=0;$oldest=null;
    $events=[];
    $complete=false;
    for($page=1;$page<=$pageLimit;$page++){
        // Reserve bounded runtime/calls for the remaining pipeline collectors.
        if(($mpCalls??0)>=40||microtime(true)-($mpStarted??microtime(true))>40)break;
        $h=$fetch($a,'/history',['page'=>$page,'pageSize'=>$pageSize,'sortKey'=>'date','sortDirection'=>'descending']);$pages++;
        if(($h['page']??$page)!=$page||($h['pageSize']??$pageSize)!=$pageSize)throw new Exception('Arr history pagination contract differs');
        $rs=$h['records']??null;
        if(!is_array($rs)||!array_is_list($rs)||count($rs)>$pageSize)throw new Exception('Arr history schema invalid');
        $old=false;
        foreach($rs as $row){
            $at=mpEpoch($row['date']??'');
            if(!$at||!isset($row['id'])||!is_int($row['id'])||$row['id']<=0)throw new Exception('Arr history identity/timestamp invalid');
            $oldest=$oldest===null?$at:min($oldest,$at);
            if($at<$cutoff){
                $old=true;
                continue;
            }
            $data=$row['data']??[];
            $events[]=['id'=>$kind.':'.($row['id']??''),'at'=>$at,'event'=>$row['eventType']??'','parentId'=>$row[$kind==='sonarr'?'seriesId':'movieId']??null,'targetId'=>$row[$kind==='sonarr'?'episodeId':'movieId']??null,'fileId'=>$row[$kind==='sonarr'?'episodeFileId':'movieFileId']??null,'downloadId'=>mpText($row['downloadId']??'',100),'reason'=>mpText($data['reason']??'',100)];
        }
        if($old||count($rs)<$pageSize||($h['totalRecords']??PHP_INT_MAX)<=$page*$pageSize){
            $complete=true;
            break;
        }
    }
    return ['events'=>$events,'complete'=>$complete,'limited'=>!$complete,'pages'=>$pages,'pageSize'=>$pageSize,'oldestAt'=>$oldest];
}
function mpCollect(){
    global $mpCalls,$mpStarted;
    $mpCalls=0;
    $mpStarted=microtime(true);
    $now=time();
    $previous=[];
    $previousFile=$GLOBALS['argv'][1]??'';
    if($previousFile&&is_file($previousFile)&&!is_link($previousFile)&&filesize($previousFile)<8388608){
        $saved=json_decode(file_get_contents($previousFile),true);
        $previous=$saved['pipeline']??[];
    }
    $out=['schema'=>1,'observedAt'=>$now,'coverage'=>[],'apps'=>[],'requests'=>[],'movies'=>[],'series'=>[],'episodes'=>[],'events'=>[],'subtitleWanted'=>[],'subtitleHealth'=>[],'plex'=>['complete'=>false,'items'=>[]],'playback'=>null];
    $ids=preg_split('/\s+/',trim(mpExec(['docker','ps','-aq'])),-1,PREG_SPLIT_NO_EMPTY);
    if(!$ids)return $out;
    $inventory=json_decode(mpExec(array_merge(['docker','inspect'],$ids)),true,512,JSON_THROW_ON_ERROR);
    if(count($inventory)!==count($ids))throw new Exception('Docker inventory changed');
    $profiles=[];
    foreach($inventory as $c){
        $name=ltrim($c['Name'],'/');
        $image=strtolower($c['Config']['Image']??'');
        foreach(['seerr','sonarr','radarr','bazarr','tautulli'] as $p)if(($c['Config']['Labels']['unraid.media.role']??'')===$p||preg_match('#(?:/|^)'.preg_quote($p,'#').'(?::|@|$)#',$image))$profiles[$p][]=$c;
        if(preg_match('~(?:^|/)(plex|plexmediaserver|pms-docker)(?::|@|$)~i',$image)||($c['Config']['Labels']['unraid.media.plex']??'')==='true'){
            $primaryId=$previous['primaryPlexMachineId']??'';
            if($primaryId!==''){
                try{$prefs=@simplexml_load_string(mpConfig($c,'/config/Library/Application Support/Plex Media Server/Preferences.xml'),'SimpleXMLElement',LIBXML_NONET);if((string)($prefs['MachineIdentifier']??'')===$primaryId)$profiles['plex'][]=$c;}catch(Throwable $ignored){}
            }elseif($name===(getenv('PIPELINE_PLEX_CONTAINER')?:'plex-media-server'))$profiles['plex'][]=$c;
        }
    }
    foreach($profiles as $profile=>$matches){
        $out['coverage'][$profile]=['complete'=>false,'detail'=>'Collection not completed'];
        if(count($matches)!==1){
            $out['coverage'][$profile]['detail']='Ambiguous installed application identity';
            continue;
        }
        $c=$matches[0];
        $out['apps'][$profile]=ltrim($c['Name'],'/');
        if(($c['State']['Running']??false)!==true){
            $out['coverage'][$profile]['detail']='Installed application is stopped';
            continue;
        }
        try{
            if(in_array($profile,['sonarr','radarr'])){
                $a=mpArr($c);
                $tagRows=mpGet($a,'/tag');
                $tags=[];
                foreach($tagRows as $tag)if(isset($tag['id'],$tag['label']))$tags[$tag['id']]=$tag['label'];
                $rows=mpGet($a,$profile==='sonarr'?'/series':'/movie');
                if(!array_is_list($rows))throw new Exception('Arr catalogue invalid');
                foreach($rows as $row){
                    $v=mpFields($row,['id','title','monitored','tmdbId','tvdbId','imdbId','hasFile','movieFileId','isAvailable','seasons','statistics','digitalRelease','physicalRelease','inCinemas','status','minimumAvailability']);
                    $v['tagLabels']=[];
                    foreach($row['tags']??[] as $tag)if(isset($tags[$tag]))$v['tagLabels'][]=$tags[$tag];
                    $v['importedAt']=mpEpoch($row['movieFile']['dateAdded']??'');
                    $v['fileId']=$row['movieFile']['id']??null;
                    $out[$profile==='sonarr'?'series':'movies'][]=$v;
                }
                $hist=mpArrHistory($a,$profile,$now-7*86400);
                $out['events']=array_merge($out['events'],$hist['events']);
                $out['coverage'][$profile.'History']=['complete'=>$hist['complete'],'limited'=>$hist['limited'],'pages'=>$hist['pages'],'oldestAt'=>$hist['oldestAt'],'detail'=>$hist['complete']?'Seven-day native history covered':'Weekly history counts are partial within the bounded collection budget; current workflow evidence remains available'];
                $out['_arr'][$profile]=$a;
            }
            elseif($profile==='seerr'){
                $d=json_decode(mpConfig($c,'/app/config/settings.json'),true,512,JSON_THROW_ON_ERROR);
                $out['seerrServerId']=$d['plex']['machineId']??null;
            $key=$d['main']['apiKey']??'';
                if(!$key)throw new Exception('Native request API key unavailable');
                $port=5055;foreach($c['Config']['Env']??[] as $env)if(preg_match('/^PORT=([0-9]+)$/',$env,$m))$port=(int)$m[1];
            $a=mpConnection($c,$port,'',false,['X-Api-Key: '.$key]);
                $combined=[];
                $requestComplete=true;
                foreach(['processing','failed','available'] as $filter){
                    $pg=mpPages($a,'/api/v1/request','seerr',['filter'=>$filter],$filter==='available'?$now-7*86400:0);
                    $requestComplete=$requestComplete&&$pg['complete'];
                    foreach($pg['rows'] as $q)$combined[$q['id']]=$q;
                }
                foreach($combined as $row){
                    $v=mpFields($row,['id','status','type','is4k','createdAt','updatedAt','seasons']);
                    $v['media']=mpFields($row['media']??[],['id','tmdbId','tvdbId','status','status4k','mediaType','plexRatingKey','externalServiceId','externalServiceId4k']);
                    $out['requests'][]=$v;
                }
                $out['coverage'][$profile]=['complete'=>$requestComplete,'detail'=>$requestComplete?'Active/failed requests and seven-day available requests covered':'Request page limit reached; older requests unverified'];
                continue;
            }
            elseif($profile==='bazarr'){
                $raw=mpConfig($c,'/config/config/config.yaml');
                $key='';
                $port=6767;
                $base='';
                $section='';
                foreach(explode("\n",$raw) as $line){
                    if(preg_match('/^([a-zA-Z_]+):\s*$/',$line,$m))$section=$m[1];
                    if(preg_match('/^  ([a-zA-Z_]+):\s*(.*?)\s*$/',$line,$m)){
                        $value=trim($m[2]," \t\r\"'");
                        if($section==='auth'&&$m[1]==='apikey')$key=$value;
                        if($section==='general'&&$m[1]==='port')$port=(int)$value;
                        if($section==='general'&&$m[1]==='base_url'&&!in_array($value,['null','None','~']))$base=$value;
                    }
                }
                if(!$key)throw new Exception('Subtitle API configuration unavailable');
                $a=mpConnection($c,$port,$base,false,['X-API-KEY: '.$key]);
                $health=mpGet($a,'/api/system/health');
                $out['subtitleHealth']=$health['data']??[];
                foreach(['episodes','movies'] as $kind){
                    $pg=mpPages($a,'/api/'.$kind.'/wanted','bazarr');
                    foreach($pg['rows'] as $row)$out['subtitleWanted'][]=array_merge(mpFields($row,['title','seriesTitle','episodeTitle','episode_number','missing_subtitles','sonarrSeriesId','sonarrEpisodeId','radarrId']),['kind'=>$kind]);
                    $out['coverage']['subtitles-'.$kind]=['complete'=>$pg['complete'],'detail'=>$pg['complete']?'Required subtitle wanted list covered':'Subtitle page limit; observed titles only'];
                    $hist=mpPages($a,'/api/'.$kind.'/history','bazarr');
                    foreach($hist['rows'] as $row){
                        $at=mpSubtitleEpoch($row['parsed_timestamp']??null,$c);
                        if($at>=$now-7*86400)$out['events'][]=['id'=>'subtitle:'.$kind.':'.($row['id']??''),'at'=>$at,'event'=>'subtitle-action','action'=>$row['action']??null,'targetId'=>$row[$kind==='episodes'?'sonarrEpisodeId':'radarrId']??null];
                    }
                    $out['coverage']['subtitle-history-'.$kind]=['complete'=>$hist['complete']||(!empty($hist['rows'])&&mpSubtitleEpoch(end($hist['rows'])['parsed_timestamp']??null,$c)>0&&mpSubtitleEpoch(end($hist['rows'])['parsed_timestamp']??null,$c)<$now-7*86400),'detail'=>'Native subtitle history; bounded pages'];
                }
            }
            elseif($profile==='plex'){
                $x=@simplexml_load_string(mpConfig($c,'/config/Library/Application Support/Plex Media Server/Preferences.xml'),'SimpleXMLElement',LIBXML_NONET);
                $out['plex']['machineId']=(string)($x['MachineIdentifier']??'');
            $token=(string)($x['PlexOnlineToken']??'');
                if(!$token)throw new Exception('Plex token unavailable');
                $a=mpConnection($c,32400,'',false,['X-Plex-Token: '.$token]);
                $sections=mpGet($a,'/library/sections',[],true);
                $complete=true;
                $unknownGuidTypes=[];
                foreach($sections->Directory as $dir){
                    $type=(string)$dir['type'];
                    if(!in_array($type,['movie','show']))continue;
                    $key=(string)$dir['key'];
                    if(!ctype_digit($key))throw new Exception('Plex section identity invalid');
                    $sectionComplete=false;
                    for($offset=0;$offset<8000;$offset+=500){
                        $doc=mpGet($a,'/library/sections/'.$key.'/all',['includeGuids'=>1,'X-Plex-Container-Start'=>$offset,'X-Plex-Container-Size'=>500],true);
                        $items=$type==='movie'?$doc->Video:$doc->Directory;
                        foreach($items as $item){
                            $guids=[];
                            foreach($item->Guid as $g)if(preg_match('#^(tmdb|tvdb|imdb)://[A-Za-z0-9]+$#',(string)$g['id']))$guids[]=(string)$g['id'];
                            if(!$guids)$unknownGuidTypes[$type]=true;
                            if($guids)$out['plex']['items'][]=['key'=>(string)$item['ratingKey'],'type'=>$type,'title'=>mpText((string)$item['title'],200),'guids'=>$guids,'addedAt'=>(int)$item['addedAt'],'section'=>$key];
                        }
                        $size=(int)$doc['size'];
                        $total=(int)($doc['totalSize']??$size);
                        if($offset+$size>=$total){
                            $sectionComplete=true;
                            break;
                        }
                        if(!$size)break;
                    }
                    $complete=$complete&&$sectionComplete;
                }
                $out['plex']['complete']=$complete;
                $out['plex']['unknownGuidTypes']=array_keys($unknownGuidTypes);
                $out['coverage'][$profile]=['complete'=>$complete,'detail'=>$complete?'Plex primary-library GUID catalogue covered':'Plex catalogue limit; absence not proven'];
                continue;
            }
            elseif($profile==='tautulli'){
                $d=mpIni(mpConfig($c,'/config/config.ini'));
                $g=$d['General']??[];
                if(empty($g['api_key'])||($g['api_enabled']??1)==0)throw new Exception('Playback history API disabled');
                $a=mpConnection($c,(int)($g['http_port']??8181),rtrim($g['http_root']??'','/'),($g['enable_https']??0)==1,[],['apikey'=>$g['api_key']]);
                $v=mpGet($a,'/api/v2',['cmd'=>'get_history','length'=>250,'start_date'=>date('Y-m-d',$now-7*86400)]);
                if(($v['response']['result']??'')!=='success')throw new Exception('Playback API response unverified');
                $h=$v['response']['data'];
                $out['playback']=['observed'=>count($h['data']??[]),'total'=>$h['recordsFiltered']??null,'complete'=>($h['recordsFiltered']??PHP_INT_MAX)<=250,'note'=>'Recorded playback sessions only; aborted playback is not automatically an error'];
            }
            $out['coverage'][$profile]=['complete'=>true,'detail'=>'Native read-only API response validated'];
        }
        catch(Throwable $e){
            $out['coverage'][$profile]=['complete'=>false,'detail'=>mpText($e->getMessage())];
        }
    }
    // Verify aired requested TV episodes only for a bounded exact-parent set.
    $needed=[];
    foreach($out['requests'] as $q){
        if(!in_array($q['status'],[2,4])||($q['type']??$q['media']['mediaType']??'')!=='tv')continue;
        foreach($out['series'] as $s)if(!empty($q['media']['tvdbId'])&&$s['tvdbId']===$q['media']['tvdbId']&&$s['monitored']&&(($s['statistics']['episodeFileCount']??0)<($s['statistics']['episodeCount']??1)))$needed[$s['id']]=true;
    }
    $targets=array_keys($needed);
    $offset=count($targets)?max(0,(int)($previous['episodeOffset']??0))%count($targets):0;
    $targets=array_merge(array_slice($targets,$offset),array_slice($targets,0,$offset));
    $out['episodeOffset']=count($targets)?($offset+24)%count($targets):0;
    foreach(array_slice($targets,0,24) as $id){
        try{
            $rows=mpGet($out['_arr']['sonarr'],'/episode',['seriesId'=>$id]);
            if(!array_is_list($rows))throw new Exception('Episode catalogue invalid');
            foreach($rows as $row)$out['episodes'][(string)$id][]=mpFields($row,['id','seriesId','tvdbId','seasonNumber','episodeNumber','monitored','hasFile','episodeFileId','airDateUtc']);
        }
        catch(Throwable $e){
            $out['coverage']['episodes-'.$id]=['complete'=>false,'detail'=>mpText($e->getMessage())];
        }
    }
    if(count($needed)>24)$out['coverage']['requested-episodes']=['complete'=>false,'detail'=>'Targeted episode budget reached; no missing-episode inference for uncollected shows'];
    $after=preg_split('/\s+/',trim(mpExec(['docker','ps','-aq'])),-1,PREG_SPLIT_NO_EMPTY);
    sort($ids);
    sort($after);
    if($ids!==$after)$out['coverage']['inventory']=['complete'=>false,'detail'=>'Docker inventory changed during observation; previous event evidence retained'];
    unset($out['_arr']);
    $out['apiCalls']=$mpCalls;
    $out['durationSeconds']=round(microtime(true)-$mpStarted,3);
    return $out;
}
if(realpath($GLOBALS['argv'][0]??'')===__FILE__ || getenv('MEDIA_PIPELINE_EMBEDDED')==='1'){
    try{
        echo json_encode(mpCollect(),JSON_THROW_ON_ERROR|JSON_INVALID_UTF8_SUBSTITUTE),"\n";
    }
    catch(Throwable $e){
        echo json_encode(['schema'=>1,'observedAt'=>time(),'coverage'=>['inventory'=>['complete'=>false,'detail'=>mpText($e->getMessage())]],'apps'=>[]]),"\n";
        exit(1);
    }
}
