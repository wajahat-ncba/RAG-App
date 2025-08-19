import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'dart:async';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:docubot/loginScreen/login_screen.dart';

class Message {
  final String text;
  final bool isUser;
  final List<Source>? sources;
  final DateTime timestamp;

  Message({
    required this.text,
    required this.isUser,
    this.sources,
    DateTime? timestamp,
  }) : timestamp = timestamp ?? DateTime.now();
}

class Source {
  final int chunkId;
  final String content;
  final String page;
  final String sourceFile;

  Source({
    required this.chunkId,
    required this.content,
    required this.page,
    required this.sourceFile
  });

  factory Source.fromJson(Map<String, dynamic> json) {
    return Source(
      chunkId: json['chunk_id'] ?? 0,
      content: json['content'] ?? '',
      page: json['page']?.toString() ?? 'Unknown',
      sourceFile: json['source_file']?.toString() ?? 'Unknown',
    );
  }
}

class ChatScreen extends StatefulWidget {
  @override
  _ChatScreenState createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final TextEditingController _controller = TextEditingController();
  final List<Message> _messages = [];
  final ScrollController _scrollController = ScrollController();
  bool _isLoading = false;
  bool _isConnected = false;
  Timer? _connectionTimer;
  String? _userName;

  // IMPORTANT: Update this to your Flask server IP
  final String baseUrl = 'http://172.19.1.61:5000';

  @override
  void initState() {
    super.initState();
    _getUserInfo();
    _checkStatus();
    // Check connection every 15 seconds
    _connectionTimer = Timer.periodic(const Duration(seconds: 15), (timer) {
      if (!_isLoading) _checkStatus();
    });
  }

  @override
  void dispose() {
    _connectionTimer?.cancel();
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _getUserInfo() {
    final user = FirebaseAuth.instance.currentUser;
    if (user != null) {
      setState(() {
        _userName = user.displayName ?? user.email?.split('@')[0] ?? 'User';
      });
    }
  }

  Future<void> _logout() async {
    showDialog(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          backgroundColor: const Color(0xff1b1e1f),
          title: const Text('Logout', style: TextStyle(color: Colors.white)),
          content: const Text('Are you sure you want to logout?', style: TextStyle(color: Colors.grey)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
            ),
            TextButton(
              onPressed: () async {
                try {
                  await FirebaseAuth.instance.signOut();
                  if (!mounted) return;
                  Navigator.pushAndRemoveUntil(
                    context,
                    MaterialPageRoute(builder: (context) => LoginScreen()),
                        (route) => false,
                  );
                } catch (e) {
                  if (!mounted) return;
                  Navigator.pop(context);
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('Error logging out: $e'),
                      backgroundColor: Colors.red,
                    ),
                  );
                }
              },
              child: const Text('Logout', style: TextStyle(color: Colors.red)),
            ),
          ],
        );
      },
    );
  }

  Future<void> _checkStatus() async {
    try {
      print('Checking connection to: $baseUrl/status');

      final response = await http.get(
        Uri.parse('$baseUrl/status'),
        headers: {'Content-Type': 'application/json'},
      ).timeout(const Duration(seconds: 10));

      print('Status response: ${response.statusCode}');

      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        print('Status data: $data');

        if (mounted) {
          setState(() {
            _isConnected = data['ready'] == true;
          });

          if (_isConnected && _messages.isEmpty) {
            _addWelcomeMessage(data);
          }
        }
      } else {
        if (mounted) {
          setState(() {
            _isConnected = false;
          });
        }
      }
    } catch (e) {
      print('Connection error: $e');
      if (mounted) {
        setState(() {
          _isConnected = false;
        });

        if (_messages.isEmpty) {
          _addMessage(
              '❌ Cannot connect to AI server at $baseUrl\n\nPlease ensure:\n1. Flask backend is running\n2. IP address is correct\n3. Both devices are on same network\n\nTap the refresh button to retry.',
              false
          );
        }
      }
    }
  }

  void _addWelcomeMessage(Map<String, dynamic> statusData) {
    final loadedFiles = statusData['pdf_files'] as List? ?? [];
    String fileNames = 'No documents';

    if (loadedFiles.isNotEmpty) {
      fileNames = loadedFiles.map((file) =>
      file is Map ? file['name'] : file.toString()
      ).join(', ');
    }

    _addMessage(
        '🤖 Welcome to DocuBot, ${_userName ?? 'User'}!',
        false
    );
  }

  void _addMessage(String text, bool isUser, [List<Source>? sources]) {
    if (mounted) {
      setState(() {
        _messages.add(Message(
          text: text,
          isUser: isUser,
          sources: sources,
          timestamp: DateTime.now(),
        ));
      });
      _scrollToBottom();
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients && mounted) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _sendMessage() async {
    final text = _controller.text.trim();
    if (text.isEmpty || _isLoading) return;

    if (!_isConnected) {
      _addMessage('❌ Not connected to AI server. Please check connection and try again.', false);
      return;
    }

    _addMessage(text, true);
    _controller.clear();

    if (mounted) {
      setState(() {
        _isLoading = true;
      });
    }

    try {
      print('Sending message to: $baseUrl/chat');

      final response = await http.post(
        Uri.parse('$baseUrl/chat'),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json',
        },
        body: json.encode({'message': text}),
      ).timeout(const Duration(seconds: 60));

      print('Chat response: ${response.statusCode}');

      if (response.statusCode == 200) {
        final data = json.decode(response.body);

        List<Source> sources = [];
        if (data['sources'] != null && data['sources'] is List) {
          sources = (data['sources'] as List)
              .map((s) => Source.fromJson(s))
              .toList();
        }

        _addMessage(data['answer'] ?? 'No response received', false, sources);
      } else {
        final errorData = json.decode(response.body);
        _addMessage(
            'Server Error (${response.statusCode}): ${errorData['error'] ?? 'Unknown error'}',
            false
        );
      }
    } catch (e) {
      print('Send message error: $e');
      _addMessage(
          '❌ Request timed out or connection error.\n\nPlease try again or check your network connection.',
          false
      );
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  void _clearChat() {
    showDialog(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          backgroundColor: const Color(0xff1b1e1f),
          title: const Text('Clear Chat', style: TextStyle(color: Colors.white)),
          content: const Text('Are you sure you want to clear all messages?', style: TextStyle(color: Colors.grey)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
            ),
            TextButton(
              onPressed: () {
                if (mounted) {
                  setState(() {
                    _messages.clear();
                  });
                }
                Navigator.pop(context);
                _checkStatus(); // This will add welcome message back
              },
              child: const Text('Clear', style: TextStyle(color: Colors.red)),
            ),
          ],
        );
      },
    );
  }

  Widget _buildSourcesWidget(List<Source> sources) {
    return Container(
      margin: const EdgeInsets.only(top: 8),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: EdgeInsets.zero,
          childrenPadding: EdgeInsets.zero,
          title: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.green[50],
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.green[200]!),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.source, size: 16, color: Colors.green[700]),
                const SizedBox(width: 6),
                Text(
                  'View Sources (${sources.length})',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: Colors.green[700],
                  ),
                ),
              ],
            ),
          ),
          children: sources.map((source) {
            return Container(
              margin: const EdgeInsets.symmetric(vertical: 4),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.grey[50],
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.grey[200]!),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.blue[100],
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      '📄 ${source.sourceFile} - Chunk ${source.chunkId} (Page ${source.page})',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: Colors.blue[700],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  // Prevent text selection in sources
                  GestureDetector(
                    onTap: () {}, // Absorb tap gestures
                    child: Text(
                      source.content,
                      style: const TextStyle(fontSize: 12, height: 1.3),
                    ),
                  ),
                ],
              ),
            );
          }).toList(),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xff000000),
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: Colors.blue,
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Icon(Icons.smart_toy, color: Colors.white, size: 20),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'DocuBot',
                    style: TextStyle(
                      color: Colors.black,
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                  Text(
                    _isConnected ? 'Online' : 'Offline',
                    style: TextStyle(
                      color: _isConnected ? Colors.green : Colors.red,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        backgroundColor: Colors.white,
        elevation: 1,
        actions: [
          // Connection Status Icon
          Container(
            margin: const EdgeInsets.only(right: 8),
            child: Icon(
              _isConnected ? Icons.cloud_done : Icons.cloud_off,
              color: _isConnected ? Colors.green : Colors.red,
              size: 24,
            ),
          ),
          // Menu
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert, color: Colors.black),
            onSelected: (value) {
              switch (value) {
                case 'refresh':
                  _checkStatus();
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Refreshing connection...'),
                      duration: Duration(seconds: 2),
                    ),
                  );
                  break;
                case 'clear':
                  _clearChat();
                  break;
                case 'logout':
                  _logout();
                  break;
              }
            },
            itemBuilder: (context) => [
              const PopupMenuItem(
                value: 'refresh',
                child: Row(
                  children: [
                    Icon(Icons.refresh, color: Colors.blue),
                    SizedBox(width: 10),
                    Text('Refresh Connection'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'clear',
                child: Row(
                  children: [
                    Icon(Icons.clear_all, color: Colors.orange),
                    SizedBox(width: 10),
                    Text('Clear Chat'),
                  ],
                ),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: 'logout',
                child: Row(
                  children: [
                    Icon(Icons.logout, color: Colors.red),
                    SizedBox(width: 10),
                    Text('Logout'),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          // Chat Messages
          Expanded(
            child: ListView.builder(
              controller: _scrollController,
              padding: const EdgeInsets.all(16),
              itemCount: _messages.length,
              itemBuilder: (context, index) {
                final message = _messages[index];
                return Container(
                  margin: const EdgeInsets.only(bottom: 16),
                  child: Row(
                    mainAxisAlignment: message.isUser
                        ? MainAxisAlignment.end
                        : MainAxisAlignment.start,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (!message.isUser)
                        Container(
                          margin: const EdgeInsets.only(right: 8, top: 2),
                          child: const CircleAvatar(
                            backgroundColor: Colors.blue,
                            radius: 16,
                            child: Icon(Icons.smart_toy, color: Colors.white),
                          ),
                        ),
                      Flexible(
                        child: Column(
                          crossAxisAlignment: message.isUser
                              ? CrossAxisAlignment.end
                              : CrossAxisAlignment.start,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: message.isUser
                                    ? Colors.blue
                                    : Colors.grey[300],
                                borderRadius: BorderRadius.circular(16),
                              ),
                              child:
                              // Prevent text selection completely
                              GestureDetector(
                                onLongPress: () {}, // Intercept long press
                                child: Text(
                                  message.text,
                                  style: TextStyle(
                                    color: message.isUser
                                        ? Colors.white
                                        : Colors.black,
                                    fontSize: 15,
                                    height: 1.4,
                                  ),
                                ),
                              ),
                            ),
                            // DO NOT show sources - removed for privacy
                            // if (message.sources != null && message.sources!.isNotEmpty)
                            //   _buildSourcesWidget(message.sources!),
                            // Timestamp
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(
                                '${message.timestamp.hour.toString().padLeft(2, '0')}:${message.timestamp.minute.toString().padLeft(2, '0')}',
                                style: TextStyle(
                                  fontSize: 10,
                                  color: Colors.grey[400],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (message.isUser)
                        Container(
                          margin: const EdgeInsets.only(left: 8, top: 2),
                          child: CircleAvatar(
                            backgroundColor: Colors.blue,
                            radius: 16,
                            child: Text(
                              _userName?.substring(0, 1).toUpperCase() ?? 'U',
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),

          // Loading Indicator
          if (_isLoading)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: const Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      valueColor: AlwaysStoppedAnimation<Color>(Colors.blue),
                    ),
                  ),
                  SizedBox(width: 12),
                  Text(
                    'AI is processing your question...',
                    style: TextStyle(color: Colors.white, fontSize: 14),
                  ),
                ],
              ),
            ),

          // Input Area
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xff000000),
              border: Border(
                top: BorderSide(color: Colors.grey[800]!, width: 1),
              ),
            ),
            child: SafeArea(
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      style: const TextStyle(color: Colors.black),
                      cursorColor: Colors.grey,
                      maxLines: null,
                      keyboardType: TextInputType.multiline,
                      textInputAction: TextInputAction.send,
                      decoration: InputDecoration(
                        hintText: _isConnected
                            ? "Ask about your documents..."
                            : "Connect to server first...",
                        hintStyle: const TextStyle(color: Colors.grey),
                        filled: true,
                        fillColor: Colors.white,
                        enabledBorder: OutlineInputBorder(
                          borderSide: BorderSide(color: Colors.grey[300]!),
                          borderRadius: BorderRadius.circular(25),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderSide: const BorderSide(color: Colors.blue),
                          borderRadius: BorderRadius.circular(25),
                        ),
                        disabledBorder: OutlineInputBorder(
                          borderSide: BorderSide(color: Colors.grey[400]!),
                          borderRadius: BorderRadius.circular(25),
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 12,
                        ),
                      ),
                      onSubmitted: (_) => _sendMessage(),
                      enabled: !_isLoading && _isConnected,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Container(
                    decoration: BoxDecoration(
                      color: (_isLoading || !_isConnected)
                          ? Colors.grey
                          : const Color(0xff1b1e1f),
                      borderRadius: BorderRadius.circular(25),
                    ),
                    child: IconButton(
                      onPressed: (_isLoading || !_isConnected) ? null : _sendMessage,
                      icon: Icon(
                        _isLoading ? Icons.hourglass_empty : Icons.send,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}