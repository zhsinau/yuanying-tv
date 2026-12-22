package com.nuvio.tv.ui.screens.player
import java.util.Locale
internal object NetworkStatusText {
 fun format(actual:Int?,limit:Int?,bufferMs:Long?,mbps:Double?,body:Int?=null,waiting:Boolean?=null):String {
  val requests=if(actual!=null&&limit!=null)"$actual / $limit" else "不可用"
  val buffer=bufferMs?.let{String.format(Locale.ROOT,"%.1f 秒",it.coerceAtLeast(0L)/1000.0)}?:"不可用"
  val speed=mbps?.takeIf{it.isFinite()&&it>=0}?.let{String.format(Locale.ROOT,"%.2f Mbps",it)}?:"不可用"
  return "在途请求 / 目标并发：$requests\n有效正文：${body?.toString() ?: "不可用"} · 必需前沿：${when(waiting){true->"等待";false->"无等待";null->"不可用"}}\n连续播放缓存：$buffer\n最近下载速度：$speed"
 }
}
