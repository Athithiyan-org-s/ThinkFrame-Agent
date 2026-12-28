// A bounded, local-only relay. PostgreSQL owns jobs; Redis receives one
// generic wake-up hint, never execution authority or a job payload.
package main

import (
    "bufio"
    "bytes"
    "context"
    "crypto/rand"
    "encoding/json"
    "errors"
    "fmt"
    "io"
    "log"
    "net"
    "net/http"
    "net/url"
    "os"
    "os/signal"
    "regexp"
    "strconv"
    "strings"
    "syscall"
    "time"
)

const socket = "/run/thinkframe/redis/redis.sock"
const maxBatch = 16
var uuidPattern = regexp.MustCompile(`^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$`)
var namespacePattern = regexp.MustCompile(`^[a-z0-9-]{1,40}$`)
var jwtPattern = regexp.MustCompile(`^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$`)

type receipt struct {
    JobID string `json:"job_id"`
    EventID string `json:"event_id"`
    LeaseToken string `json:"lease_token"`
}

// Accept the exact PostgREST receipt. The standard struct decoder otherwise
// accepts case-folded aliases and silently replaces repeated JSON fields.
func (r *receipt) UnmarshalJSON(raw []byte) error {
    d:=json.NewDecoder(bytes.NewReader(raw))
    invalid:=errors.New("invalid dispatch receipt")
    if start,err:=d.Token();err!=nil||start!=json.Delim('{'){return invalid}
    var row receipt
    fields:=map[string]*string{"job_id":&row.JobID,"event_id":&row.EventID,"lease_token":&row.LeaseToken}
    for d.More(){
        key,err:=d.Token()
        name,ok:=key.(string)
        if err!=nil||!ok{return invalid}
        value:=fields[name]
        if value==nil||d.Decode(value)!=nil||!uuidPattern.MatchString(*value)||
            *value=="00000000-0000-0000-0000-000000000000"{return invalid}
        delete(fields,name)
    }
    if end,err:=d.Token();err!=nil||end!=json.Delim('}')||len(fields)!=0{return invalid}
    *r=row
    return nil
}

type relay struct {
    origin string
    key string
    worker string
    channel string
    client *http.Client
}

func workerID() (string,error) {
    var value [16]byte
    if _,err:=rand.Read(value[:]);err!=nil{return "",err}
    value[6]=(value[6]&15)|64
    value[8]=(value[8]&63)|128
    return fmt.Sprintf("%x-%x-%x-%x-%x",value[0:4],value[4:6],value[6:8],value[8:10],value[10:16]),nil
}

func configure() (*relay,error) {
    if os.Getenv("THINKFRAME_DISPATCH_ENABLED")!="true" {return nil,errors.New("dispatch disabled")}
    origin,err:=url.Parse(os.Getenv("THINKFRAME_DISPATCH_SUPABASE_URL"))
    if err!=nil||origin.Scheme!="http"||origin.User!=nil||origin.RawQuery!=""||origin.ForceQuery||
        origin.Fragment!=""||origin.Opaque!=""||(origin.Path!=""&&origin.Path!="/")||
        (origin.Hostname()!="127.0.0.1"&&origin.Hostname()!="localhost"&&origin.Hostname()!="::1"){
        return nil,errors.New("invalid local database origin")
    }
    port,err:=strconv.Atoi(origin.Port())
    if err!=nil||port<1||port>65535{return nil,errors.New("explicit local port required")}
    file,err:=os.Open("/run/secrets/dispatch-role")
    if err!=nil{return nil,errors.New("worker identity unavailable")}
    defer file.Close()
    info,err:=file.Stat()
    if err!=nil||!info.Mode().IsRegular()||info.Size()>8194{return nil,errors.New("invalid identity file")}
    raw,err:=io.ReadAll(io.LimitReader(file,8195))
    key:=strings.TrimRight(string(raw),"\r\n")
    if err!=nil||len(raw)>8194||len(key)>8192||!jwtPattern.MatchString(key){
        return nil,errors.New("invalid worker identity")
    }
    ns:=os.Getenv("THINKFRAME_REDIS_NAMESPACE")
    if !namespacePattern.MatchString(ns){return nil,errors.New("invalid coordination namespace")}
    id,err:=workerID()
    if err!=nil{return nil,errors.New("worker identity unavailable")}
    // Resolve localhost explicitly; do not use a proxy or follow redirects.
    host:=origin.Hostname()
    if host=="localhost"{host="127.0.0.1"}
    dialer:=&net.Dialer{Timeout:2*time.Second,KeepAlive:15*time.Second}
    transport:=&http.Transport{
        Proxy:nil,DisableCompression:true,MaxConnsPerHost:2,MaxIdleConnsPerHost:2,
        IdleConnTimeout:15*time.Second,ResponseHeaderTimeout:5*time.Second,
        DialContext:func(ctx context.Context,network,addr string)(net.Conn,error){
            return dialer.DialContext(ctx,"tcp",net.JoinHostPort(host,strconv.Itoa(port)))
        },
    }
    return &relay{origin:"http://"+net.JoinHostPort(host,strconv.Itoa(port)),key:key,worker:id,
        channel:"thinkframe:"+ns+":job-wakeup:v1",
        client:&http.Client{Transport:transport,Timeout:7*time.Second,
            CheckRedirect:func(*http.Request,[]*http.Request)error{return http.ErrUseLastResponse}}},nil
}

func (r *relay) rpc(ctx context.Context,name string,payload any,result any) error {
    if name!="claim_dispatch_outbox"&&name!="ack_dispatch_outbox"{return errors.New("unsupported rpc")}
    raw,err:=json.Marshal(payload)
    if err!=nil||len(raw)>8192{return errors.New("invalid rpc body")}
    request,err:=http.NewRequestWithContext(ctx,http.MethodPost,r.origin+"/rest/v1/rpc/"+name,bytes.NewReader(raw))
    if err!=nil{return errors.New("invalid rpc request")}
    request.Header.Set("apikey",r.key)
    request.Header.Set("Authorization","Bearer "+r.key)
    request.Header.Set("Content-Type","application/json")
    request.Header.Set("Accept","application/json")
    request.Header.Set("Accept-Encoding","identity")
    response,err:=r.client.Do(request)
    if err!=nil{return errors.New("rpc outcome unknown")}
    defer response.Body.Close()
    if response.StatusCode!=200{return errors.New("rpc unavailable")}
    body,err:=io.ReadAll(io.LimitReader(response.Body,16385))
    if err!=nil||len(body)>16384{return errors.New("rpc response bound")}
    d:=json.NewDecoder(bytes.NewReader(body))
    d.DisallowUnknownFields()
    if err=d.Decode(result);err!=nil{return errors.New("invalid rpc response")}
    var extra any
    if d.Decode(&extra)!=io.EOF{return errors.New("unexpected rpc response")}
    return nil
}

func resp(args ...string) string {
    var result strings.Builder
    fmt.Fprintf(&result,"*%d\r\n",len(args))
    for _,arg:=range args {fmt.Fprintf(&result,"$%d\r\n%s\r\n",len(arg),arg)}
    return result.String()
}

func line(reader *bufio.Reader)(string,error){
    value,err:=reader.ReadSlice('\n')
    if err!=nil||len(value)>128||len(value)<2||value[len(value)-2]!='\r'{
        return "",errors.New("invalid Redis response")
    }
    return string(value[:len(value)-2]),nil
}

func (r *relay) wake(ctx context.Context) error {
    // One bounded atomic list hint matches the existing Python BLPOP consumer.
    conn,err:=(&net.Dialer{Timeout:time.Second}).DialContext(ctx,"unix",socket)
    if err!=nil{return errors.New("Redis unavailable")}
    defer conn.Close()
    if err=conn.SetDeadline(time.Now().Add(2*time.Second));err!=nil{return err}
    payload:=resp("MULTI")+resp("LPUSH",r.channel,"wake")+resp("LTRIM",r.channel,"0","0")+
        resp("EXPIRE",r.channel,"10")+resp("EXEC")
    if _,err=io.WriteString(conn,payload);err!=nil{return errors.New("Redis outcome unknown")}
    reader:=bufio.NewReaderSize(conn,256)
    for _,expected:=range []string{"+OK","+QUEUED","+QUEUED","+QUEUED","*3"}{
        value,err:=line(reader)
        if err!=nil||value!=expected{return errors.New("Redis transaction unconfirmed")}
    }
    length,err:=line(reader)
    if err!=nil||!strings.HasPrefix(length,":"){return errors.New("Redis push unconfirmed")}
    n,err:=strconv.Atoi(strings.TrimPrefix(length,":"))
    if err!=nil||n<1||n>1000000{return errors.New("Redis push unconfirmed")}
    trim,err:=line(reader)
    if err!=nil||trim!="+OK"{return errors.New("Redis trim unconfirmed")}
    expiry,err:=line(reader)
    if err!=nil||expiry!=":1"{return errors.New("Redis expiry unconfirmed")}
    return nil
}

func (r *relay) once(ctx context.Context)(int,error){
    var rows []receipt
    if err:=r.rpc(ctx,"claim_dispatch_outbox",map[string]any{"p_worker":r.worker,"p_limit":maxBatch},&rows);err!=nil{return 0,err}
    if rows==nil||len(rows)>maxBatch{return 0,errors.New("invalid claim batch")}
    jobs,events,tokens:=map[string]bool{},map[string]bool{},map[string]bool{}
    for _,row:=range rows{
        if jobs[row.JobID]||events[row.EventID]||tokens[row.LeaseToken]{return 0,errors.New("invalid lease binding")}
        jobs[row.JobID],events[row.EventID],tokens[row.LeaseToken]=true,true,true
    }
    if len(rows)==0{return 0,nil}
    if err:=r.wake(ctx);err!=nil{return 0,err}
    // Acknowledgement may race an authoritative claim, cancellation or requeue.
    // Stale lease tokens never delete a newer event. No ambiguous write replay.
    var removed *int
    if err:=r.rpc(ctx,"ack_dispatch_outbox",map[string]any{"p_worker":r.worker,"p_receipts":rows},&removed);err!=nil{return 0,err}
    if removed==nil||*removed<0||*removed>len(rows){return 0,errors.New("invalid acknowledgement")}
    return len(rows),nil
}

func main(){
    log.SetFlags(log.LstdFlags|log.LUTC)
    r,err:=configure()
    if err!=nil{log.Print("dispatch configuration unavailable");os.Exit(1)}
    defer r.client.CloseIdleConnections()
    ctx,stop:=signal.NotifyContext(context.Background(),os.Interrupt,syscall.SIGTERM)
    defer stop()
    log.Print("dispatch relay started")
    lastError:=time.Time{}
    for ctx.Err()==nil{
        n,err:=r.once(ctx)
        delay:=500*time.Millisecond
        if err!=nil{
            delay=2*time.Second
            if time.Since(lastError)>=30*time.Second{log.Print("dispatch relay unavailable; PostgreSQL polling remains authoritative");lastError=time.Now()}
        }else if n>0{
            log.Printf("dispatch wake confirmed; batch=%d",n)
        }
        timer:=time.NewTimer(delay)
        select{case <-ctx.Done():timer.Stop();case <-timer.C:}
    }
}
