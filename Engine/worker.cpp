#include "whisper.h"
#include <iostream>
#include <fstream>
#include <string>
#include <vector>
#include <cstdint>
#include <cstring>
#include <algorithm>
#include <memory>
#include <stdexcept>
#include <cstdlib>
#ifdef __APPLE__
#include <pthread.h>
#include <pthread/qos.h>
#endif

static uint16_t u16(const unsigned char* p){return uint16_t(p[0])|(uint16_t(p[1])<<8);}
static uint32_t u32(const unsigned char* p){return uint32_t(p[0])|(uint32_t(p[1])<<8)|(uint32_t(p[2])<<16)|(uint32_t(p[3])<<24);}
static std::vector<float> wav(const std::string& path){
 std::ifstream in(path,std::ios::binary|std::ios::ate);
 auto size=in.tellg();if(size<44||size>3844096)throw std::runtime_error("Invalid WAV size");
 std::vector<unsigned char>b(static_cast<size_t>(size));in.seekg(0);in.read((char*)b.data(),size);
 if(!in||memcmp(b.data(),"RIFF",4)||memcmp(b.data()+8,"WAVE",4))throw std::runtime_error("Invalid WAV header");
 bool fmt=false;std::vector<float> samples;
 for(size_t i=12;i+8<=b.size();){
  uint32_t n=u32(b.data()+i+4);size_t p=i+8;if(n>b.size()-p)throw std::runtime_error("Truncated WAV");
  if(!memcmp(b.data()+i,"fmt ",4)){fmt=n>=16&&u16(b.data()+p)==1&&u16(b.data()+p+2)==1&&u32(b.data()+p+4)==16000&&u16(b.data()+p+14)==16;}
  if(!memcmp(b.data()+i,"data",4)){if(n%2)throw std::runtime_error("Invalid PCM");samples.reserve(n/2);for(size_t j=0;j<n;j+=2)samples.push_back((int16_t)u16(b.data()+p+j)/32768.0f);}
  i=p+n+(n%2);
 }
 if(!fmt||samples.empty())throw std::runtime_error("Expected 16k mono PCM");return samples;
}
// Model tokens can contain incomplete or invalid UTF-8 byte sequences.
// Preserve every valid sequence and explicitly mark damaged bytes with U+FFFD.
// JSON output must always be Unicode, both in live events and final results.
static std::string valid_utf8(const char* value, size_t& replacements){
 std::string output;
 if(!value)return output;
 const auto* p=reinterpret_cast<const unsigned char*>(value);
 const size_t n=std::strlen(value);
 output.reserve(n);
 for(size_t i=0;i<n;){
  const unsigned char c=p[i];
  if(c<0x80){output.push_back(static_cast<char>(c));++i;continue;}
  size_t len=0;
  if(c>=0xc2&&c<=0xdf)len=2;
  else if(c>=0xe0&&c<=0xef)len=3;
  else if(c>=0xf0&&c<=0xf4)len=4;
  bool ok=len!=0 && len<=n-i;
  if(ok){
   for(size_t j=1;j<len;++j)if((p[i+j]&0xc0)!=0x80){ok=false;break;}
   if(ok&&((c==0xe0&&p[i+1]<0xa0)||(c==0xed&&p[i+1]>=0xa0)||(c==0xf0&&p[i+1]<0x90)||(c==0xf4&&p[i+1]>=0x90)))ok=false;
  }
  if(ok){output.append(reinterpret_cast<const char*>(p+i),len);i+=len;}
  else{output.append("\xef\xbf\xbd",3);++replacements;++i;}
 }
 return output;
}
static void quote(std::ostream& out,const char* value){
 size_t repaired=0;
 const std::string clean=valid_utf8(value,repaired);
 if(repaired)std::cerr<<"[WARN] Replaced "<<repaired<<" invalid UTF-8 byte(s) in model output; review replacement markers."<<std::endl;
 out<<'"';for(const unsigned char c:clean){
  if(c=='"'||c=='\\')out<<'\\'<<c;
  else if(c<32){const char* hex="0123456789abcdef";out<<"\\u00"<<hex[c>>4]<<hex[c&15];}
  else out<<c;
 }out<<'"';
}
// Aggregate engine token timestamps into whitespace-delimited words without
// decoding individual (possibly incomplete UTF-8) tokens. No guessed timing.
static void word_times(std::ostream& out,whisper_context* ctx,int i){
 struct Word{std::string text;int64_t a=-1,b=-1;bool valid=true;};
 std::vector<Word> words;Word word;
 auto flush=[&](){if(!word.text.empty()){words.push_back(word);word=Word{};}};
 const int64_t lo=whisper_full_get_segment_t0(ctx,i),hi=whisper_full_get_segment_t1(ctx,i);
 std::string joined;
 for(int k=0;k<whisper_full_n_tokens(ctx,i);++k){
  if(whisper_full_get_token_id(ctx,i,k)>=whisper_token_eot(ctx))continue;
  const char* raw=whisper_full_get_token_text(ctx,i,k);if(!raw)continue;
  const std::string part(raw);joined+=part;
  const auto data=whisper_full_get_token_data(ctx,i,k);
  auto space=[](unsigned char c){return c==' '||c=='\t'||c=='\n'||c=='\r';};
  int runs=0;bool in=false;
  for(unsigned char c:part){if(space(c))in=false;else if(!in){++runs;in=true;}}
  for(unsigned char c:part){
   if(space(c)){flush();continue;}
   word.text+=char(c);
   if(runs>1||data.t0<0||data.t1<data.t0||data.t0<lo||data.t1>hi)word.valid=false;
   else{word.a=word.a<0?data.t0:std::min(word.a,data.t0);word.b=std::max(word.b,data.t1);}
  }
 }
 flush();
 size_t repaired=0;
 const std::string clean=valid_utf8(joined.c_str(),repaired);
 out<<",\"words\":[";
 bool first=true;
 if(!repaired && clean==whisper_full_get_segment_text(ctx,i)){
  for(const auto& w:words){
   if(!w.valid||w.a<0||w.b<=w.a)continue;
   if(!first)out<<',';first=false;
   out<<"{\"text\":";quote(out,w.text.c_str());
   out<<",\"start\":"<<w.a/100.0<<",\"end\":"<<w.b/100.0<<'}';
  }
 }
 out<<']';
}
static void progress(whisper_context*,whisper_state*,int n,void*){std::cout<<"PROGRESS "<<n<<std::endl;}
static void segment_event(whisper_context*,whisper_state* state,int n_new,void*){
 const int count=whisper_full_n_segments_from_state(state);
 const char* lang=whisper_lang_str(whisper_full_lang_id_from_state(state));
 for(int i=std::max(0,count-n_new);i<count;++i){
  std::cout<<"SEGMENT {\"index\":"<<i<<",\"start\":"<<whisper_full_get_segment_t0_from_state(state,i)/100.0<<",\"end\":"<<whisper_full_get_segment_t1_from_state(state,i)/100.0<<",\"language\":";
  quote(std::cout,lang?lang:"");std::cout<<",\"text\":";
  quote(std::cout,whisper_full_get_segment_text_from_state(state,i));std::cout<<"}"<<std::endl;
 }
}
static void apply_profile(const std::string& profile){
#ifdef __APPLE__
 if(profile=="light")pthread_set_qos_class_self_np(QOS_CLASS_UTILITY,0);
 else if(profile=="fast")pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED,0);
 else pthread_set_qos_class_self_np(QOS_CLASS_DEFAULT,0);
#else
 (void)profile;
#endif
}
int main(int argc,char** argv){
 if(argc==2 && std::string(argv[1])=="--test-utf8"){
  size_t repaired=0;
  const std::string good="\xd8\xb3\xd9\x84\xd8\xa7\xd9\x85 \xf0\x9f\x98\x80";
  if(valid_utf8(good.c_str(),repaired)!=good || repaired)return 10;
  const std::string bad="A\xdb" "B\xed\xa0\x80" "C\xf4\x90\x80\x80" "D\xe2\x82";
  const std::string expected="A\xef\xbf\xbd" "B\xef\xbf\xbd\xef\xbf\xbd\xef\xbf\xbd" "C\xef\xbf\xbd\xef\xbf\xbd\xef\xbf\xbd\xef\xbf\xbd" "D\xef\xbf\xbd\xef\xbf\xbd";
  if(valid_utf8(bad.c_str(),repaired)!=expected || repaired!=10)return 11;
  std::cout<<"PASS UTF-8 valid Persian/emoji preservation and invalid/truncated/surrogate/out-of-range byte repair"<<std::endl;
  return 0;
 }
 if(argc<4 || argc>6)return 2;
 const std::string lang=argc>=5?argv[4]:"fa";
 if(lang!="auto" && whisper_lang_id(lang.c_str())<0){std::cerr<<"Unsupported language"<<std::endl;return 2;}
 const int threads=std::clamp(atoi(argv[2]),1,8);
 apply_profile(argc==6?argv[5]:"balanced");
 auto cp=whisper_context_default_params();cp.use_gpu=std::string(argv[3])=="metal";cp.flash_attn=false;
 std::unique_ptr<whisper_context,decltype(&whisper_free)> ctx(whisper_init_from_file_with_params(argv[1],cp),whisper_free);
 if(!ctx)return 3;std::cout<<"READY"<<std::endl;
 std::string line;
 while(std::getline(std::cin,line)){
  const auto split=line.find('\t');if(split==std::string::npos){std::cout<<"ERROR"<<std::endl;continue;}
  try{
   const auto second=line.find('\t',split+1);
   const auto third=second==std::string::npos?std::string::npos:line.find('\t',second+1);
   const auto output=line.substr(split+1,second==std::string::npos?std::string::npos:second-split-1);
   int chunk_threads=threads;
   if(second!=std::string::npos){
    chunk_threads=std::clamp(atoi(line.substr(second+1,third==std::string::npos?std::string::npos:third-second-1).c_str()),1,8);
    if(third!=std::string::npos)apply_profile(line.substr(third+1));
   }
   auto samples=wav(line.substr(0,split));
   // Same language and decoding strategy as the existing CLI; clear context between independent chunks.
   auto p=whisper_full_default_params(WHISPER_SAMPLING_BEAM_SEARCH);
   p.language=lang.c_str();p.n_threads=chunk_threads;p.translate=false;p.no_context=true;p.token_timestamps=true;
   p.print_progress=false;p.print_realtime=false;p.print_timestamps=false;p.print_special=false;
   p.progress_callback=progress;p.new_segment_callback=segment_event;
   std::cout<<"PROGRESS 0"<<std::endl;
   if(whisper_full(ctx.get(),p,samples.data(),(int)samples.size())!=0)throw std::runtime_error("Inference failed");
   std::ofstream out(output,std::ios::binary);
   if(!out)throw std::runtime_error("Cannot write result");
   const char* detected=whisper_lang_str(whisper_full_lang_id(ctx.get()));
   out<<"{\"language\":";quote(out,detected?detected:"");out<<",\"segments\":[";
   for(int i=0;i<whisper_full_n_segments(ctx.get());i++){
    if(i)out<<',';
    out<<"{\"start\":"<<whisper_full_get_segment_t0(ctx.get(),i)/100.0<<",\"end\":"<<whisper_full_get_segment_t1(ctx.get(),i)/100.0<<",\"text\":";
    quote(out,whisper_full_get_segment_text(ctx.get(),i));word_times(out,ctx.get(),i);out<<'}';
   }
   out<<"]}";out.close();if(!out)throw std::runtime_error("Write failed");std::cout<<"DONE"<<std::endl;
  }catch(const std::exception& e){std::cerr<<"[ERROR] "<<e.what()<<std::endl;std::cout<<"ERROR "<<e.what()<<std::endl;}
 }
}
