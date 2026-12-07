## 프로젝트 정보

### 스택
- 백엔드(`backend/`): Spring Boot 3, Java 21, Spring Data JPA(Hibernate), PostgreSQL, Flyway
- 프런트엔드(`frontend/`): React 18, TypeScript, Vite, TanStack Query, React Router
- 테스트: JUnit 5와 Testcontainers, Vitest와 Testing Library

### 구조
- 백엔드는 도메인별 패키지(`order`, `member` 등) 안에 컨트롤러, 서비스, 리포지토리를 둔다.
- 프런트엔드는 화면을 `src/pages`에, 서버 호출을 `src/api`에 둔다.

### 지켜야 할 규칙
- 스키마는 Flyway 마이그레이션으로만 바꾼다. 이미 적용된 `V*.sql` 파일은 수정하지 않는다.
- `spring.jpa.open-in-view`를 껐다. 트랜잭션 밖에서 지연 로딩하면 예외가 난다.
- 엔티티를 API 응답으로 그대로 내보내지 않고 DTO로 변환한다.
- 권한은 서비스 메서드의 `@PreAuthorize`로 검사한다. 회원은 자기 데이터만 조회할 수 있어야 한다.
- 금액은 `BigDecimal`로 계산한다.
- 서버 데이터는 TanStack Query로 다룬다. 데이터를 바꾼 뒤에는 관련 쿼리 키를 무효화한다.

### 작업 방식
- PR은 계획서(`docs/plan/`) 항목 여러 개를 묶어 올린다. 커밋 사이에는 다음 항목이 채울 화면이나 API가 비어 있을 수 있다.
- 프런트엔드 PR은 백엔드 PR이 먼저 머지된 뒤에 올린다. 프런트엔드가 기대는 API는 백엔드 작업 브랜치에만 있을 수 있다.
- 화면 구성과 문구는 디자인 시안(`docs/design/screens/`)을 따른다. 시안에 없는 UI는 제안하지 않는다.
- 이번 PR 범위를 넘는 공용화는 그 자리에서 고치지 않고 `docs/BACKLOG.md`에 적는다. 거기 적힌 중복은 지적하지 않는다.

### 심각도 기준
- 높음: 권한 우회, 데이터 손상, 운영 장애로 이어지는 문제
- 중간: 특정 입력이나 흐름에서 기능이 틀리게 동작하는 문제
- 낮음: 지금은 동작하지만 규칙이 바뀌면 어긋날 수 있는 중복이나 누락

### 지적하지 않을 것
- `frontend/src/api/generated`: OpenAPI 명세로 생성한 코드다.
