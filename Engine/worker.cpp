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
static void quote(std::ostream& out,const char* value){
 out<<'"';for(const unsigned char* p=(const unsigned char*)value;*p;p++){
  unsigned char c=*p;
  if(c=='"'||c=='\\')out<<'\\'<<c;
  else if(c<32){const char* hex="0123456789abcdef";out<<"\\u00"<<hex[c>>4]<<hex[c&15];}
  else out<<c;
 }out<<'"';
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
int main(int argc,char** argv){
 if(argc!=4 && argc!=5)return 2;
 const std::string lang=argc==5?argv[4]:"fa";
 if(lang!="auto" && whisper_lang_id(lang.c_str())<0){std::cerr<<"Unsupported language"<<std::endl;return 2;}
 const int threads=std::clamp(atoi(argv[2]),1,8);
 auto cp=whisper_context_default_params();cp.use_gpu=std::string(argv[3])=="metal";cp.flash_attn=false;
 std::unique_ptr<whisper_context,decltype(&whisper_free)> ctx(whisper_init_from_file_with_params(argv[1],cp),whisper_free);
 if(!ctx)return 3;std::cout<<"READY"<<std::endl;
 std::string line;
 while(std::getline(std::cin,line)){
  const auto split=line.find('\t');if(split==std::string::npos){std::cout<<"ERROR"<<std::endl;continue;}
  try{
   auto samples=wav(line.substr(0,split));
   // Same language and decoding strategy as the existing CLI; clear context between independent chunks.
   auto p=whisper_full_default_params(WHISPER_SAMPLING_BEAM_SEARCH);
   p.language=lang.c_str();p.n_threads=threads;p.translate=false;p.no_context=true;
   p.print_progress=false;p.print_realtime=false;p.print_timestamps=false;p.print_special=false;
   p.progress_callback=progress;p.new_segment_callback=segment_event;
   std::cout<<"PROGRESS 0"<<std::endl;
   if(whisper_full(ctx.get(),p,samples.data(),(int)samples.size())!=0)throw std::runtime_error("Inference failed");
   std::ofstream out(line.substr(split+1),std::ios::binary);
   if(!out)throw std::runtime_error("Cannot write result");
   const char* detected=whisper_lang_str(whisper_full_lang_id(ctx.get()));
   out<<"{\"language\":";quote(out,detected?detected:"");out<<",\"segments\":[";
   for(int i=0;i<whisper_full_n_segments(ctx.get());i++){
    if(i)out<<',';
    out<<"{\"start\":"<<whisper_full_get_segment_t0(ctx.get(),i)/100.0<<",\"end\":"<<whisper_full_get_segment_t1(ctx.get(),i)/100.0<<",\"text\":";
    quote(out,whisper_full_get_segment_text(ctx.get(),i));out<<'}';
   }
   out<<"]}";out.close();if(!out)throw std::runtime_error("Write failed");std::cout<<"DONE"<<std::endl;
  }catch(const std::exception&){std::cout<<"ERROR"<<std::endl;}
 }
}
