from langchain.retrievers import AmazonKendraRetriever
from langchain.prompts import PromptTemplate
from langchain.chains import ConversationalRetrievalChain
from langchain.llms.bedrock import Bedrock

import json
import boto3
import base64
import gzip
import io
import os

session = boto3.Session()

Region = os.environ["REGION"]
Topic_Arn = os.environ["TOPIC_ARN"]
Kendra_Id = os.environ["KENDRA_ID"]

def run_chain(chain, prompt: str, history=[]):
    result = chain({"question": prompt, "chat_history": history})
    return {
        "answer": result['answer'],
        "source_documents": result['source_documents']
    }

# AWS Kendra 검색 기능을 사용해 문서 정보 추출/ 언어 모델(LLM) 설정 후, Kendra를 통해 추출된 정보 기반으로 언어 모델(LLM)에 질문
def build_chain():
  BEDROCK_CLIENT = session.client("bedrock-runtime", "us-east-1")
  
  # 언어 모델 설정
  # https://docs.aws.amazon.com/ko_kr/bedrock/latest/userguide/model-parameters-anthropic-claude-text-completion.html
  # model_kwargs -> 모델에 대한 추가 설정을 위한 추론 파라미터
  # max_tokens_to_sample : 최대 생성 토큰 수 , top_k : 상위 토큰 후보 수, anthropic_version : 모델 버전
  # model_id -> 모델 ID
  llm = Bedrock(
      region_name = Region,
      model_kwargs={"max_tokens_to_sample":300,"temperature":1,"top_k":250,"top_p":0.999,"anthropic_version":"bedrock-2023-05-31"},
      model_id="anthropic.claude-v2",
      client=BEDROCK_CLIENT
  )
  
  # Kendra 설정
  retriever = AmazonKendraRetriever(index_id=Kendra_Id,top_k=5,region_name=Region)

  # 프롬프트 템플릿 설정
  prompt_template = """Human: This is a friendly conversation between a human and an AI. 
  The AI is talkative and provides specific details from its context but limits it to 240 tokens.
  If the AI does not know the answer to a question, it truthfully says it 
  does not know.

  Assistant: OK, got it, I'll be a talkative truthful AI assistant.

  Human: Here are a few documents in <documents> tags:
  <documents>
  {context}
  </documents>
  If you can't provide a detailed answer for {question} yourself, Please refer to the document above.
  If you are still unable to provide an answer, then answer 'I don't know'.

  Assistant:
  """

  # context -> 검색된 문서 내용 
  # question -> 에러 메시지
  PROMPT = PromptTemplate(
      template=prompt_template, input_variables=["context", "question"]
  )

  # 대화형 검색 체인 생성 -> 검색된 문서를 기반으로 대화를 나누는 체인 생성  
  qa = ConversationalRetrievalChain.from_llm(
        llm=llm, 
        retriever=retriever, 
        return_source_documents=True, 
        combine_docs_chain_kwargs={"prompt":PROMPT},
        verbose=True)

  return qa


def publish_messages(messages):
    SNS_CLIENT = session.client('sns')
    
    chain = build_chain()
    
    # 에러 메시지별 대화형 검색 체인 호출을 통한 솔루션 확인 및 SNS Publish
    for msg in messages:
        result = run_chain(chain, msg)
        sources = []
        if 'source_documents' in result:
            for d in result['source_documents']:
                sources.append(d.metadata['source'])
        # SNS 메시지 구조
        message = {
            "version": "1.0",
            "source": "custom",
            "id": "c-weihfjdsf",
            "content": {
                "textType": "client-markdown",
                "description": ":warning:  *Error Message* \n" + msg +" \n\n\n " + 
                ":robot_face:  *Suggested Solution(by Claude v2)* \n" + result['answer'] + "\n\n\n\n",
                "nextSteps": sources
            }
        }
        response = SNS_CLIENT.publish(TopicArn=Topic_Arn, Message=json.dumps(message))


# 인코딩/압축된 이벤트 정보 디코딩 및 압축 해제 -> 에러 메시지 리턴
def decode_event_data(event):
    encoded_data = event[0]['data']
    decoded_data = base64.b64decode(encoded_data)
    buffer = io.BytesIO(decoded_data)

    with gzip.GzipFile(fileobj=buffer, mode='rb') as f:
        decompressed_data = f.read()

    data_json = json.loads(decompressed_data.decode())
    
    return [log_event['message'] for log_event in data_json['logEvents']]

def lambda_handler(event, context):
    messages = decode_event_data(event)
    publish_messages(messages)