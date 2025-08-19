from flask import Flask, request, jsonify
from flask_cors import CORS
import os
import re
from langchain_community.vectorstores import FAISS
from langchain_anthropic import ChatAnthropic
from langchain_huggingface import HuggingFaceEmbeddings
from langchain_community.document_loaders import PyPDFLoader
from langchain.text_splitter import RecursiveCharacterTextSplitter
from langchain.chains import RetrievalQA
from langchain.prompts import PromptTemplate

app = Flask(__name__)
CORS(app)

# Configuration - Add your PDF files here (including table-based ones)
PDF_FILES = [
    r"C:\Users\KDS\Office_chatbot\Agriculture.pdf",
    r"C:\Users\KDS\Office_chatbot\Wajahat Ali.pdf",
    r"C:\Users\KDS\Office_chatbot\Production-Sales-March-2024.pdf",
]

os.environ["ANTHROPIC_API_KEY"] = "sk-ant-api03-_LFKG7ecToQ-ykTzNwAA"

# Global variables
qa_chain = None
vectorstore = None
embeddings = HuggingFaceEmbeddings(model_name="sentence-transformers/all-MiniLM-L6-v2")

def clean_table_text(text):
    """Enhanced text cleaning for table-based content"""
    # Preserve table structure indicators
    text = re.sub(r'\s+', ' ', text)  # Normalize whitespace but preserve structure
    
    # Clean page numbers and headers/footers
    text = re.sub(r'(\n)?page \d+ of \d+(\n)?', '', text, flags=re.IGNORECASE)
    text = re.sub(r'(\n)?\d{1,3}\s?\n', '\n', text)
    
    # Preserve table-like patterns (numbers, currency, dates)
    # Don't remove colons, commas, or other table separators
    text = re.sub(r'[^\w\s.,!?\-:;()\'"@$%/\|\+\=\[\]]', '', text)
    
    # Keep lines that might be table headers or data
    lines = []
    for line in text.split('\n'):
        stripped = line.strip()
        # Keep lines with table-like content (numbers, currency, etc.)
        if (len(stripped) > 5 or 
            re.search(r'\d', stripped) or  # Contains numbers
            re.search(r'[$€£¥]', stripped) or  # Contains currency
            ':' in stripped or  # Contains colons (common in tables)
            '|' in stripped):  # Contains pipes (table separators)
            lines.append(stripped)
    
    return ' '.join(lines)

def setup_rag():
    """Load multiple PDFs with enhanced table processing"""
    global qa_chain, vectorstore
    
    try:
        all_chunks = []
        total_pages = 0
        
        # Load all PDF files
        for pdf_file in PDF_FILES:
            if not os.path.exists(pdf_file):
                print(f"⚠️ Warning: PDF not found: {pdf_file}")
                continue
                
            print(f"📄 Loading PDF: {os.path.basename(pdf_file)}")
            
            # Load PDF with enhanced settings
            loader = PyPDFLoader(pdf_file)
            documents = loader.load()
            
            if not documents:
                print(f"⚠️ No content extracted from {os.path.basename(pdf_file)}")
                continue
            
            total_pages += len(documents)
            print(f"📋 Extracted {len(documents)} pages from {os.path.basename(pdf_file)}")
            
            # Add enhanced metadata for each document
            for i, doc in enumerate(documents):
                doc.metadata['source_file'] = os.path.basename(pdf_file)
                doc.metadata['file_path'] = pdf_file
                doc.metadata['page_number'] = i + 1
                doc.metadata['total_pages'] = len(documents)
                
                # Detect if page contains table-like content
                content = doc.page_content.lower()
                has_tables = (
                    content.count('|') > 5 or  # Pipe separators
                    content.count('\t') > 3 or  # Tab separators
                    len(re.findall(r'\d+[.,]\d+', content)) > 3 or  # Numbers with decimals
                    len(re.findall(r'\$\d+', content)) > 2  # Currency values
                )
                doc.metadata['has_tables'] = has_tables
                
                # Clean content while preserving table structure
                doc.page_content = clean_table_text(doc.page_content)
            
            # Enhanced text splitter for table content
            text_splitter = RecursiveCharacterTextSplitter(
                chunk_size=1200,  # Larger chunks to keep table rows together
                chunk_overlap=300,  # More overlap to preserve context
                separators=["\n\n", "\n", ". ", "! ", "? ", "; ", ": ", ", ", " ", ""],
                keep_separator=True,
                length_function=len
            )
            chunks = text_splitter.split_documents(documents)
            
            # Add chunk-specific metadata
            for j, chunk in enumerate(chunks):
                chunk.metadata['chunk_index'] = j
                chunk.metadata['chunk_id'] = f"{os.path.basename(pdf_file)}_chunk_{j}"
                
                # Analyze chunk content type
                content = chunk.page_content.lower()
                chunk.metadata['content_type'] = 'table' if chunk.metadata.get('has_tables', False) else 'text'
            
            print(f"✂️ Created {len(chunks)} chunks from {os.path.basename(pdf_file)}")
            all_chunks.extend(chunks)
        
        if not all_chunks:
            print("❌ No PDFs loaded successfully!")
            return False
        
        print(f"📚 Total: {len(all_chunks)} chunks from {total_pages} pages across {len([f for f in PDF_FILES if os.path.exists(f)])} documents")
        
        # Create vector database from all chunks
        print("🔍 Creating enhanced vector store...")
        vectorstore = FAISS.from_documents(all_chunks, embeddings)
        
        # FIXED: Simplified prompt that works better with Claude
        prompt = PromptTemplate(
            input_variables=["context", "question"],
            template="""You are a helpful document assistant. Use the provided context to answer questions accurately.

Context: {context}

Question: {question}

Instructions:
- Answer based on the provided context
- If the context doesn't contain relevant information, say "I don't have information about this topic in the loaded documents."
- Be specific and cite relevant details from the context
- For numerical data, use exact figures from the context

Answer:"""
        )
        
        # Setup Claude with more lenient settings
        llm = ChatAnthropic(
            model="claude-3-haiku-20240307",
            temperature=0.1,  # Slightly more flexible
            max_tokens=800,   # Reduced for more reliable responses
            anthropic_api_key=os.environ.get("ANTHROPIC_API_KEY")
        )
        
        # Create QA chain with simpler retrieval
        qa_chain = RetrievalQA.from_chain_type(
            llm=llm,
            retriever=vectorstore.as_retriever(
                search_type="similarity",
                search_kwargs={"k": 4}  # Reduced number of chunks for better performance
            ),
            chain_type="stuff",
            chain_type_kwargs={"prompt": prompt},
            return_source_documents=True
        )
        
        print("✅ RAG system ready!")
        return True
        
    except Exception as e:
        print(f"❌ Error setting up RAG: {e}")
        import traceback
        traceback.print_exc()
        return False

def is_question_relevant(question, source_documents):
    """Simplified relevance check"""
    if not source_documents or not question:
        return False
    
    # Simple word matching approach
    question_words = question.lower().split()
    question_words = [word for word in question_words if len(word) > 3]  # Filter short words
    
    if not question_words:
        return True  # If no significant words, let it through
    
    # Check if any source document contains at least one question word
    for doc in source_documents:
        content = doc.page_content.lower()
        if any(word in content for word in question_words):
            return True
    
    return False

@app.route('/chat', methods=['POST'])
def chat():
    """Fixed chat endpoint with better error handling"""
    try:
        data = request.get_json()
        question = data.get('message', '').strip()
        
        if not question:
            return jsonify({"error": "No question provided"}), 400
        
        if qa_chain is None:
            return jsonify({
                "error": "System not ready", 
                "answer": "System is not ready. Please try again later.",
                "sources": []
            }), 500
        
        print(f"💬 Processing question: {question}")
        
        try:
            # Get answer from RAG system
            result = qa_chain({"query": question})
            answer = result.get("result", "").strip()
            source_documents = result.get("source_documents", [])
            
            print(f"🤖 Raw answer: {answer}")
            print(f"📚 Found {len(source_documents)} source documents")
            
            # DO NOT show chunks to users - keep documents private
            sources = []  # Always empty - no chunks displayed to users
            
            # Basic relevance check
            if not answer or answer.lower() in ["", "no answer", "i don't know"]:
                answer = "I don't have information about this topic in the loaded documents."
            
            return jsonify({
                "answer": answer,
                "sources": sources,
                "query": question,
                "status": "success"
            })
            
        except Exception as llm_error:
            print(f"❌ LLM Error: {str(llm_error)}")
            return jsonify({
                "answer": "I encountered an error processing your question. Please try again.",
                "sources": [],
                "query": question,
                "status": "error"
            })
        
    except Exception as e:
        print(f"❌ Chat error: {str(e)}")
        import traceback
        traceback.print_exc()
        
        return jsonify({
            "error": f"Processing error: {str(e)}",
            "answer": "Sorry, I encountered an error. Please try again.",
            "sources": []
        }), 500

@app.route('/status', methods=['GET'])
def status():
    """Status check endpoint"""
    try:
        loaded_files = []
        missing_files = []
        
        for pdf_file in PDF_FILES:
            filename = os.path.basename(pdf_file)
            if os.path.exists(pdf_file):
                file_size = os.path.getsize(pdf_file) / (1024 * 1024)  # Size in MB
                
                file_info = {
                    "name": filename,
                    "size_mb": round(file_size, 2),
                    "path": pdf_file
                }
                loaded_files.append(file_info)
            else:
                missing_files.append(filename)
        
        return jsonify({
            "ready": qa_chain is not None,
            "vectorstore_ready": vectorstore is not None,
            "pdf_files": loaded_files,
            "missing_files": missing_files,
            "total_files": len(loaded_files),
            "api_key_set": bool(os.environ.get("ANTHROPIC_API_KEY")),
            "server_status": "running"
        })
        
    except Exception as e:
        return jsonify({
            "ready": False,
            "error": str(e),
            "server_status": "error"
        })

@app.route('/test', methods=['GET'])
def test():
    """Test endpoint to verify the system is working"""
    try:
        if qa_chain is None:
            return jsonify({"status": "error", "message": "QA chain not initialized"})
        
        # Simple test query
        test_result = qa_chain({"query": "What is this document about?"})
        
        return jsonify({
            "status": "success",
            "message": "System is working",
            "test_answer": test_result.get("result", "No answer")[:100] + "..."
        })
        
    except Exception as e:
        return jsonify({
            "status": "error",
            "message": f"Test failed: {str(e)}"
        })

@app.route('/documents', methods=['GET'])
def list_documents():
    """List all loaded documents"""
    try:
        docs_info = []
        for pdf_file in PDF_FILES:
            if os.path.exists(pdf_file):
                filename = os.path.basename(pdf_file)
                file_size = os.path.getsize(pdf_file) / (1024 * 1024)
                
                docs_info.append({
                    "filename": filename,
                    "size_mb": round(file_size, 2),
                    "status": "loaded"
                })
        
        return jsonify({
            "documents": docs_info,
            "total_count": len(docs_info)
        })
        
    except Exception as e:
        return jsonify({"error": str(e)}), 500

@app.route('/', methods=['GET'])
def home():
    """Home page"""
    return jsonify({
        "message": "RAG Chatbot Backend",
        "endpoints": ["/status", "/chat", "/documents", "/test"],
        "status": "online"
    })

if __name__ == '__main__':
    print("🚀 Starting RAG Chatbot Backend...")
    print("📁 PDF Files to load:")
    
    for pdf in PDF_FILES:
        exists = "✅" if os.path.exists(pdf) else "❌"
        print(f"   {exists} {os.path.basename(pdf)}")
    
    print("\n🔧 Setting up RAG system...")
    if setup_rag():
        print("\n✅ Starting Flask server...")
        print("🌐 Server available at:")
        print("   📱 Mobile: http://172.19.1.61:5000")
        print("   💻 Local: http://127.0.0.1:5000")
        print("   🧪 Test: http://172.19.1.61:5000/test")
        app.run(debug=True, host='0.0.0.0', port=5000)
    else:
        print("❌ Failed to setup RAG system. Check PDF files and API key.")