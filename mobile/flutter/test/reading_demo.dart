import 'package:code_assistant/conversation.dart';
import 'package:code_assistant/main.dart';
import 'package:flutter/material.dart';

const readingDemo = r'''## 验证传输内容

每个分块都参与下一步计算。

$$ H_i = \operatorname{SHA256}(H_{i-1} \Vert h_i) $$

### 下载流程

~~~mermaid
graph TD
  A[请求分块] --> B{校验通过}
  B -->|是| C[保存到本机]
  B -->|否| D[停止下载]
~~~
''';
void main() => runApp(
  MaterialApp(
    theme: theme(Brightness.light),
    debugShowCheckedModeBanner: false,
    home: Scaffold(
      appBar: AppBar(title: const Text('传输说明.md')),
      body: SafeArea(
        child: Builder(
          builder: (context) => ListView(
            padding: const EdgeInsets.all(16),
            children: markdown(
              context,
              readingDemo.replaceAll('~~~', String.fromCharCode(96) * 3),
            ).toList(),
          ),
        ),
      ),
    ),
  ),
);
