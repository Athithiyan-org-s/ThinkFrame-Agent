package com.thinkframe.mobile

import android.content.Intent
import android.net.Uri
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.json.JSONObject

private data class Link(val actor:String,val researcher:String,val revision:Int)

@Composable
fun ResearcherWorks(api:NativeApi,workspace:String,enabled:Boolean,select:(String)->Unit){
    val context=LocalContext.current
    val scope=rememberCoroutineScope()
    var link by remember{mutableStateOf<Link?>(null)}
    var works by remember{mutableStateOf(emptyList<Pair<String,String>>())}
    var nextCursor by remember{mutableStateOf<String?>(null)}
    var notice by remember{mutableStateOf("")}
    var busy by remember{mutableStateOf(false)}
    val ready=enabled&&!busy
    fun load(previous:Link?,cursor:String?=null){
        if(!ready)return
        busy=true;notice=""
        if(cursor==null){link=null;works=emptyList();nextCursor=null}
        else link=null
        scope.launch{
            try{
                val actor=api.approvalIdentity()
                val command=JSONObject().put("operation","status")
                if(previous!=null){
                    require(previous.actor==actor)
                    command.put("operation","works").put("revision",previous.revision)
                    if(cursor!=null)command.put("cursor",cursor)
                }
                val response=JSONObject(api.templateCommand(workspace,actor,"orcid",command))
                require(response.getString("workspace_id")==workspace && response.getString("actor_id")==actor &&
                    api.approvalIdentity()==actor)
                if(response.isNull("researcher")){
                    notice="No linked researcher."
                    return@launch
                }
                val current=Link(actor,response.getString("researcher"),response.getInt("revision"))
                val returnedCursor=if(response.isNull("next_cursor"))null else response.getString("next_cursor")
                require((returnedCursor==null||(returnedCursor.length<=2048 &&
                    Regex("^[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]{43}$").matches(returnedCursor))) &&
                    (previous!=null||returnedCursor==null))
                if(previous!=null){
                    require(current==previous)
                    val records=response.getJSONArray("works")
                    require(records.length()<=10)
                    val page=List(records.length()){index->
                        val record=records.getJSONObject(index)
                        val title=record.getString("title")
                        val doi=record.getString("doi")
                        require(title.length in 1..240&&doi.length in 1..173)
                        title to doi
                    }
                    if(cursor!=null){
                        val existing=works.map{it.second.lowercase()}.toSet()
                        works=works+page.filter{it.second.lowercase() !in existing}
                    }else works=page
                    if(page.isEmpty())notice=if(returnedCursor==null)
                        "No supported public DOI records returned."
                    else "No supported DOI records on this page. Load the next page."
                }
                nextCursor=returnedCursor
                link=current
            }catch(e:CancellationException){throw e}
            catch(_:APIConflictException){
                link=null;nextCursor=null;works=emptyList()
                notice="Public works changed or continuation expired. Refresh researcher identity and request the first page again."
            }
            catch(_:Exception){
                link=null;nextCursor=null
                notice="Could not continue public works. Refresh researcher identity and request the first page again."
            }
            finally{busy=false}
        }
    }
    api.integrationLink()?.let{url->
        TextButton({
            try{context.startActivity(Intent(Intent.ACTION_VIEW,Uri.parse(url)).addCategory(Intent.CATEGORY_BROWSABLE))}
            catch(_:Exception){notice="Unable to open integrations."}
        },enabled=ready){Text("Manage ORCID in the same browser account and workspace")}
    }
    TextButton({load(null)},enabled=ready){Text("Refresh researcher identity")}
    link?.let{row->
        Text(row.researcher)
        TextButton({load(row)},enabled=ready){Text("Request first page of up to ten public DOIs")}
        works.forEach{(title,doi)->
            Text(title)
            TextButton({select(doi)},enabled=ready){Text("Select "+doi)}
        }
        nextCursor?.let{cursor->
            TextButton({load(row,cursor)},enabled=ready){Text("Load next page")}
        }
    }
    if(notice.isNotEmpty())Text(notice)
}
