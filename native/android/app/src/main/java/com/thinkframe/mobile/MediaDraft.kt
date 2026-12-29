package com.thinkframe.mobile

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.Matrix
import android.graphics.Paint
import android.media.AudioAttributes
import android.media.MediaDataSource
import android.media.MediaMetadataRetriever
import android.media.AudioFormat
import android.media.AudioTrack
import android.media.ExifInterface
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.*
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.roundToInt

private data class Render(val bytes:ByteArray,val image:Bitmap?=null,val rate:Int=0)

private fun thumbnail(bytes:ByteArray,mime:String,side:Int,gray:Boolean):Render{
    val options=BitmapFactory.Options().apply{inJustDecodeBounds=true}
    BitmapFactory.decodeByteArray(bytes,0,bytes.size,options)
    val w=options.outWidth
    val h=options.outHeight
    require((options.outMimeType==mime||(mime=="image/bmp"&&options.outMimeType=="image/x-ms-bmp"))&&w in 1..8192&&h in 1..8192&&w*h<=24000000)
    val orientation=if(mime=="image/jpeg")bytes.inputStream().use{
        ExifInterface(it).getAttributeInt(ExifInterface.TAG_ORIENTATION,1)
    }else 1
    options.inJustDecodeBounds=false
    options.inSampleSize=1
    while(maxOf(w,h)/(options.inSampleSize*2)>=side)options.inSampleSize*=2
    val input=requireNotNull(BitmapFactory.decodeByteArray(bytes,0,bytes.size,options))
    return renderPixels(input,orientation,side,gray)
}

private fun renderPixels(input:Bitmap,orientation:Int,side:Int,gray:Boolean):Render{
    val scale=minOf(1f,side.toFloat()/maxOf(input.width,input.height))
    val width=maxOf(1,(input.width*scale).roundToInt())
    val height=maxOf(1,(input.height*scale).roundToInt())
    val rotated=orientation in 5..8
    val out=Bitmap.createBitmap(if(rotated)height else width,if(rotated)width else height,Bitmap.Config.ARGB_8888)
    val transform=Matrix().apply{
        setTranslate(-input.width/2f,-input.height/2f)
        postScale(width.toFloat()/input.width,height.toFloat()/input.height)
        when(orientation){
            2->postScale(-1f,1f)
            3->postRotate(180f)
            4->postScale(1f,-1f)
            5->{postRotate(90f);postScale(-1f,1f)}
            6->postRotate(90f)
            7->{postRotate(90f);postScale(1f,-1f)}
            8->postRotate(-90f)
        }
        postTranslate(out.width/2f,out.height/2f)
    }
    val paint=Paint(Paint.FILTER_BITMAP_FLAG)
    if(gray)paint.colorFilter=ColorMatrixColorFilter(ColorMatrix().apply{setSaturation(0f)})
    Canvas(out).drawBitmap(input,transform,paint)
    input.recycle()
    val buffer=ByteArrayOutputStream()
    require(out.compress(Bitmap.CompressFormat.PNG,100,buffer)&&buffer.size() in 1..33554432)
    return Render(buffer.toByteArray(),image=out)
}

private fun captureFrame(bytes:ByteArray,mp4:Boolean,ms:Long,side:Int,gray:Boolean):Render{
    require(bytes.size in 12..33554432 && ms in 0L until 600000L)
    if(mp4) require(String(bytes,4,4,Charsets.US_ASCII)=="ftyp")
    else require(ByteBuffer.wrap(bytes).int==0x1a45dfa3)
    val source=object:MediaDataSource(){
        override fun getSize()=bytes.size.toLong()
        override fun close(){}
        override fun readAt(position:Long,buffer:ByteArray,offset:Int,size:Int):Int{
            require(position>=0 && size>=0 && offset>=0 && offset<=buffer.size-size)
            if(size==0)return 0
            if(position>=bytes.size)return -1
            val count=minOf(size,bytes.size-position.toInt())
            bytes.copyInto(buffer,offset,position.toInt(),position.toInt()+count)
            return count
        }
    }
    val decoder=MediaMetadataRetriever()
    try{
        decoder.setDataSource(source)
        fun field(key:Int)=requireNotNull(decoder.extractMetadata(key)).toLong()
        val w=field(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
        val h=field(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
        val duration=field(MediaMetadataRetriever.METADATA_KEY_DURATION)
        require(duration in 1L..600000L && ms<duration && w in 1L..4096L && h in 1L..4096L && w*h<=8847360L)
        val input=requireNotNull(decoder.getFrameAtTime(ms*1000,MediaMetadataRetriever.OPTION_CLOSEST))
        require(input.width in 1..4096 && input.height in 1..4096 && input.width*input.height<=8847360)
        return renderPixels(input,1,side,gray)
    }finally{decoder.release();source.close()}
}

private fun speechClip(bytes:ByteArray,start:Int,seconds:Int,normalize:Boolean):Render{
    val input=ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
    fun tag(index:Int)=String(bytes,index,4,Charsets.US_ASCII)
    fun u16(index:Int)=input.getShort(index).toInt() and 65535
    require(bytes.size>=44&&tag(0)=="RIFF"&&tag(8)=="WAVE"&&input.getInt(4)==bytes.size-8)
    require(start in 0..2200&&seconds in 1..20)
    var p=12
    var chunks=0
    var format=0
    var samples=0
    var length=0
    while(p<bytes.size){
        require(++chunks<=256&&p+8<=bytes.size)
        val size=input.getInt(p+4)
        require(size in 0..(bytes.size-p-8))
        when(tag(p)){
            "fmt "->{
                require(format==0&&size>=16&&u16(p+8)==1&&u16(p+22)==16)
                format=p+8
            }
            "data"->{require(samples==0);samples=p+8;length=size}
        }
        p+=8+size+size%2
    }
    require(p==bytes.size&&format>0&&samples>0)
    val tracks=u16(format+2)
    val rate=input.getInt(format+4)
    require(tracks in 1..2 && rate in 8000..48000 && u16(format+12)==2*tracks &&
        input.getInt(format+8)==2*tracks*rate && length%(2*tracks)==0)
    val count=minOf(seconds*rate,length/(2*tracks)-start*rate)
    require(count*4>=rate)
    val out=ByteBuffer.allocate(44+count*2).order(ByteOrder.LITTLE_ENDIAN)
    out.put("RIFF".toByteArray()).putInt(36+count*2).put("WAVEfmt ".toByteArray()).putInt(16)
        .putShort(1).putShort(1).putInt(rate).putInt(2*rate).putShort(2).putShort(16)
        .put("data".toByteArray()).putInt(2*count)
    var peak=0
    repeat(count){index->
        val pos=samples+2*tracks*(index+start*rate)
        val left=input.getShort(pos).toInt()
        val value=if(tracks==1)left else (left+input.getShort(pos+2))/2
        peak=maxOf(peak,abs(value))
        out.putShort(value.toShort())
    }
    if(normalize&&peak>0)repeat(count){index->
        val pos=44+index*2
        out.putShort(pos,(out.getShort(pos)*31128/peak).toShort())
    }
    return Render(out.array(),rate=rate)
}

@Composable
internal fun MediaDraft(api:NativeApi,workspace:String,actor:String,path:String,enabled:Boolean,generated:ByteArray?=null,
                        upload:(String,ByteArray)->Unit){
    val scope=rememberCoroutineScope()
    val resolver=LocalContext.current.contentResolver
    val audio=path.endsWith(".wav")
    val movie=path.endsWith(".mp4")||path.endsWith(".webm")||path.endsWith(".mov")
    val filename=if(audio)"thinkframe-clip.wav" else if(movie)"thinkframe-frame.png" else "thinkframe-image.png"
    var side by remember{mutableIntStateOf(960)}
    var gray by remember{mutableStateOf(false)}
    var start by remember{mutableStateOf("0")}
    var seconds by remember{mutableStateOf("20")}
    var normalize by remember{mutableStateOf(false)}
    var result by remember{mutableStateOf<Render?>(null)}
    var notice by remember{mutableStateOf("")}
    var busy by remember{mutableStateOf(false)}
    var player by remember{mutableStateOf<AudioTrack?>(null)}
    val ready=enabled&&!busy
    fun clear(){player?.release();player=null;result=null;notice=""}
    DisposableEffect(Unit){onDispose{player?.release()}}
    val save=rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument(if(audio)"audio/wav" else "image/png")){uri->
        val draft=result
        if(uri==null||draft==null)busy=false
        else scope.launch{
            try{
                require(uri.scheme=="content"&&api.approvalIdentity()==actor)
                withContext(Dispatchers.IO){
                    requireNotNull(resolver.openOutputStream(uri,"wt")).use{it.write(draft.bytes)}
                }
                notice="Exported copy."
            }catch(e:CancellationException){throw e}
            catch(_:Exception){notice="Export unconfirmed."}
            finally{busy=false}
        }
    }
    if(audio){
        Text("16-bit PCM WAV at 8–48 kHz. The output is mono and stops at the end of the source.")
        OutlinedTextField(start,{start=it;clear()},enabled=ready,label={Text("Start in whole seconds")})
        OutlinedTextField(seconds,{seconds=it;clear()},enabled=ready,label={Text("Length in seconds (1–20)")})
        Row{Checkbox(normalize,{normalize=it;clear()},enabled=ready);Text("Normalize peak to 95%")}
    }else{
        if(movie){
            Text("Select a nearby frame in an MP4 or WebM up to ten minutes. Codec support depends on your device.")
            OutlinedTextField(start,{start=it;clear()},enabled=ready,label={Text("Time in milliseconds")})
        }
        Text("Longest side · "+side+" pixels")
        Row{
            listOf(320,640,960,1280,1920).forEach{size->
                TextButton({side=size;clear()},enabled=ready&&side!=size,contentPadding=PaddingValues(2.dp)){Text(size.toString())}
            }
        }
        Row{Checkbox(gray,{gray=it;clear()},enabled=ready);Text("Grayscale")}
    }
    Button({
        busy=true;clear()
        scope.launch{
            try{
                val bytes=generated ?: api.mediaObject(workspace,actor,path,"download")
                val rendered=withContext(Dispatchers.Default){
                    if(audio)speechClip(bytes,start.toInt(),seconds.toInt(),normalize)
                    else if(movie)captureFrame(bytes,!path.endsWith(".webm"),start.toLong(),side,gray)
                    else thumbnail(bytes,mediaType(workspace,actor,path),side,gray)
                }
                require(api.approvalIdentity()==actor)
                result=rendered
            }catch(e:CancellationException){throw e}
            catch(_:Exception){notice="Check file, dimensions, time range and workspace access."}
            finally{busy=false}
        }
    },enabled=ready){Text(if(generated==null)"Download and process on device" else "Preview on device")}
    if(busy)LinearProgressIndicator()
    if(notice.isNotEmpty())Text(notice)
    result?.let{draft->
        draft.image?.let{Image(it.asImageBitmap(),"Edited image",Modifier.fillMaxWidth().heightIn(max=320.dp))}
        if(audio){
            TextButton({
                try{
                    player?.release()
                    val length=draft.bytes.size-44
                    val track=AudioTrack.Builder().setTransferMode(AudioTrack.MODE_STATIC)
                        .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).build())
                        .setAudioFormat(AudioFormat.Builder().setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                            .setSampleRate(draft.rate).setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build())
                        .setBufferSizeInBytes(length).build()
                    player=track
                    require(track.write(draft.bytes,44,length)==length)
                    track.play()
                }catch(_:Exception){player?.release();player=null;notice="Audio playback unavailable."}
            },enabled=ready){Text("Play preview")}
            TextButton({player?.release();player=null},enabled=ready){Text("Stop preview")}
        }
        TextButton({
            try{busy=true;save.launch(filename)}catch(_:Exception){busy=false;notice="File picker unavailable."}
        },enabled=ready){Text("Export copy")}
        TextButton({upload(filename,draft.bytes)},enabled=ready){Text("Save as new private file")}
    }
}

@Composable
internal fun CameraDraft(enabled:Boolean,review:(ByteArray)->Unit) {
    val context=LocalContext.current
    val camera=remember(context){context.packageManager.hasSystemFeature(android.content.pm.PackageManager.FEATURE_CAMERA_ANY)}
    if(!camera){
        Text("Camera unavailable. Choose an existing image instead.")
        return
    }
    var draft by remember{mutableStateOf<Render?>(null)}
    var waiting by remember{mutableStateOf(false)}
    var message by remember{mutableStateOf("")}
    val launcher=rememberLauncherForActivityResult(ActivityResultContracts.TakePicturePreview()){ bitmap->
        val expected=waiting
        waiting=false
        if(!expected || bitmap==null){
            bitmap?.recycle()
            message="No camera image received."
        }else try{
            require(bitmap.width in 1..2048 && bitmap.height in 1..2048 && bitmap.byteCount<=16777216)
            draft=renderPixels(bitmap,1,960,false)
            message="Review this PNG before uploading. Only the resized pixels will be sent."
        }catch(_:Exception){
            bitmap.recycle()
            message="Unsupported camera preview. Choose an existing image instead."
        }
    }
    if(message.isNotBlank())Text(message)
    val current=draft
    if(current==null){
        Text("The device camera app supplies a thumbnail and may keep a copy. ThinkFrame uploads only after confirmation.")
        OutlinedButton({
            waiting=true
            try{launcher.launch(null)}
            catch(_:Exception){waiting=false;message="Camera unavailable or access denied."}
        },enabled=enabled&&!waiting){Text("Open camera for a thumbnail")}
    }else{
        current.image?.let { Image(it.asImageBitmap(),"Captured thumbnail",Modifier.fillMaxWidth().heightIn(max=280.dp)) }
        OutlinedButton({review(current.bytes)},enabled=enabled){Text("Review thumbnail upload")}
        TextButton({draft=null;message=""},enabled=enabled){Text("Discard thumbnail")}
    }
}
